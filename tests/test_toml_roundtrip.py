"""TOML 模板往返不变量：导出的模板回读后必须与原配置等价，且可正常仿真。

回归锚点：曾有 bug——to_toml 漏写 release_at，导致 load 步回读后变成
release_at="end"，无环静态检查直接抛 ModelConfigError，用 --config 运行即失败。
"""
import pytest

from beamyard.config import DEFAULT_ROUTES, RunConfig, ScenarioParams, default_demand
from beamyard.model import SimulationEngine

from .conftest import make_demand


def _template_roundtrip(tmp_path) -> RunConfig:
    src = RunConfig(scenario=ScenarioParams(), routes=DEFAULT_ROUTES,
                    demand=make_demand(6))
    path = tmp_path / "cfg.toml"
    src.to_toml(path)
    return RunConfig.from_toml(path)


def test_toml_roundtrip_preserves_release_at(tmp_path):
    cfg = _template_roundtrip(tmp_path)
    load = [st for st in cfg.routes["B32"] if st.name == "load"][0]
    wait = [st for st in cfg.routes["B32"] if st.name == "wait_install"][0]
    # 默认路线语义：storage 由 wait_install 在架梁时刻释放，load 只保留运输(不 release)
    assert load.release == () or load.release_at == "start"
    assert wait.wait_until == "install" and wait.release == ("storage",), \
        "wait_install 步 wait_until/release 回读丢失"


def test_toml_loaded_config_simulates_successfully(tmp_path):
    cfg = _template_roundtrip(tmp_path)
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 6
    assert out.makespan_h > 0


def test_toml_roundtrip_equivalence(tmp_path):
    cfg = _template_roundtrip(tmp_path)
    assert cfg.routes == DEFAULT_ROUTES                 # StepDef 全字段等价
    assert cfg.scenario.truck_out is True
    assert all(it.beam_type in cfg.routes for it in cfg.demand)


def test_toml_split_three_files_roundtrip(tmp_path):
    """scenario/process/demand 三个独立文件往返 == 原配置。"""
    cfg = RunConfig(scenario=ScenarioParams(),
                    routes=DEFAULT_ROUTES,
                    demand=default_demand(n_b32=20, n_t24=10))
    files = cfg.to_toml_split(tmp_path / "splits")
    loaded = RunConfig.from_toml_split(
        scenario_path=files[0], process_path=files[1], demand_path=files[2])
    assert loaded.scenario == cfg.scenario
    assert loaded.routes == cfg.routes
    assert loaded.demand == cfg.demand


def test_toml_split_partial_load_falls_back_to_defaults(tmp_path):
    """只给 scenario 文件 → 其余用内置默认，且不炸。"""
    cfg = RunConfig(scenario=ScenarioParams(beds=7))
    files = cfg.to_toml_split(tmp_path / "p")
    loaded = RunConfig.from_toml_split(scenario_path=files[0])
    assert loaded.scenario.beds == 7
    assert loaded.routes == DEFAULT_ROUTES
    assert loaded.demand == default_demand()


def test_toml_split_install_rhythm_merges_from_demand_file(tmp_path):
    """[install] 节在 demand 文件中 → 加载后并入 scenario，并随引擎生效补 install_h。"""
    cfg = RunConfig(
        scenario=ScenarioParams(install_start=240.0, install_per_day=1.0),
        routes=DEFAULT_ROUTES,
        demand=make_demand(4),
    )
    files = cfg.to_toml_split(tmp_path / "d")
    loaded = RunConfig.from_toml_split(demand_path=files[2])
    assert loaded.scenario.install_start == 240.0
    assert loaded.scenario.install_per_day == 1.0
    eng = SimulationEngine(loaded)
    assert all(d.install_h is not None for d in eng.cfg.demand)


def test_custom_resource_via_resources_dotted_key(tmp_path):
    """[scenario] 里用 resources.键名 定义自定义资源，工序引用后能注册并运行。"""
    path = tmp_path / "c.toml"
    path.write_text(
        "[scenario]\nname='c'\nbeds=1\nresources.curing_shed = 1\n"
        "[[routes.B32]]\nname='rebar'\nprocess_time=1.0\nacquire=['rebar_station']\n"
        "[[routes.B32]]\nname='cure'\nprocess_time=2.0\nacquire=['curing_shed']\n"
        "[[demand]]\nbeam_type='B32'\nqty=1\n",
        encoding="utf-8",
    )
    cfg = RunConfig.from_toml(path)
    assert cfg.scenario.extra_resources == {"curing_shed": 1}
    assert cfg.scenario.build_resource_capacities()["curing_shed"] == 1
    out = SimulationEngine(cfg).run_replication(0)
    assert "curing_shed" in out.resource_stats
    assert out.resource_stats["curing_shed"].cap == 1


def test_resource_labels_display_in_report(tmp_path):
    """resource_labels 解析生效：报表里自定义资源显示中文名而非英文键。"""
    from beamyard.analyze import text_report
    from beamyard.scenarios import run_scenario

    path = tmp_path / "l.toml"
    path.write_text(
        "[scenario]\nresources.rebar_crew = 1\n"
        "resource_labels.rebar_crew = '钢筋绑扎班组'\n"
        "resource_labels_short.rebar_crew = '班组'\n"
        "[[routes.B32]]\nname='rebar'\nprocess_time=1.0\n"
        "acquire=['rebar_station','rebar_crew']\n"
        "[[demand]]\nbeam_type='B32'\nqty=1\n",
        encoding="utf-8",
    )
    cfg = RunConfig.from_toml(path)
    assert cfg.scenario.resource_labels == {"rebar_crew": "钢筋绑扎班组"}
    assert cfg.scenario.resource_labels_short == {"rebar_crew": "班组"}
    res = run_scenario(cfg)
    assert "rebar_crew" in res.rep_outputs[0].resource_stats
    rep = text_report(res, cfg)
    assert "钢筋绑扎班组" in rep


def test_unknown_scenario_field_raises_helpful_error(tmp_path):
    """未知字段不再静默丢弃：报错并提示自定义资源的正确写法。"""
    path = tmp_path / "bad.toml"
    path.write_text("[scenario]\ncuring_sheds = 2\n", encoding="utf-8")
    with pytest.raises(ValueError, match="curing_sheds"):
        RunConfig.from_toml(path)


def test_default_routes_themselves_are_acyclic():
    # 内置默认 routes 必须直接能跑（to_toml 前的前置防线）
    from beamyard.config import RunConfig
    cfg = RunConfig(scenario=ScenarioParams(replications=1, collect_detail=False),
                    routes=DEFAULT_ROUTES, demand=default_demand(n_b32=4, n_t24=2))
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 6


def test_toml_qty_row_expands(tmp_path):
    """[[demand]] 不写 beam_id、写 qty → 按类型自动编号展开。"""
    path = tmp_path / "compact.toml"
    path.write_text(
        "[scenario]\nname='compact'\nreplications=1\ncollect_detail=false\n"
        "[[demand]]\nbeam_type='B32'\nqty=3\nrelease_time=0.0\n"
        "[[demand]]\nbeam_type='B32'\nqty=2\nrelease_time=12.0\n"
        "[[demand]]\nbeam_type='T24'\nqty=1\n"
        "[[demand]]\nbeam_id='X-1'\nbeam_type='T24'\ndue_h=100.0\n",
        encoding="utf-8",
    )
    cfg = RunConfig.from_toml(path)
    ids = [(d.beam_id, d.beam_type, d.release_time, d.due_h) for d in cfg.demand]
    assert ids == [
        ("B32-001", "B32", 0.0, None), ("B32-002", "B32", 0.0, None),
        ("B32-003", "B32", 0.0, None),
        ("B32-004", "B32", 12.0, None), ("B32-005", "B32", 12.0, None),
        ("T24-001", "T24", 0.0, None),
        ("X-1", "T24", 0.0, 100.0),
    ]
    assert len(cfg.demand) == 7


def test_toml_compact_template_roundtrip_equal_demand(tmp_path):
    src = RunConfig(scenario=ScenarioParams(), routes=DEFAULT_ROUTES,
                    demand=default_demand(n_b32=20, n_t24=10))  # 默认需求
    path = tmp_path / "c.toml"
    src.to_toml(path)
    loaded = RunConfig.from_toml(path)
    assert loaded.demand == src.demand  # 压缩后往返不变