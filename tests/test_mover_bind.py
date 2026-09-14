"""move.bind：登车时绑定一台台车，本梁后续 move 全程复用同一台，release_bound 后释放。

修复的现场问题：一条链里多次 move 各自从池里重新派工，同一片梁中途会换台座（回放里看到"跨线"）。
"""
from __future__ import annotations

import pytest

from beamyard.config import RunConfig, ScenarioParams, StepDef, TrackDef, MoverDef
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine

# 台车环：load → form → cure → back → load
_POS = ("load", "form", "cure", "back")
_EDGES = {"load-form": 50.0, "form-cure": 60.0, "cure-back": 40.0, "back-load": 30.0}


def _bind_cfg(n_pallets: int = 2, n_beams: int = 2, beds: int = 2,
              bind: bool = True) -> RunConfig:
    movers = {
        f"pallet{i + 1}": MoverDef(track="loop", start="load", speed=2.0)
        for i in range(n_pallets)
    }
    mv = {"mover": "pallet", "from": "load", "to": "form"}
    if bind:
        mv["bind"] = True
    route = (
        StepDef("mount", 1.0, acquire=("bed",), hold=("bed",)),
        StepDef("to_form", 0.0, move=dict(mv)),
        StepDef("formwork", 5.0),
        # 不写 from：应"从当前位"继续，用的还是登车时绑定的那台
        StepDef("to_cure", 0.0, move={"mover": "pallet", "to": "cure"}),
        StepDef("cure", 10.0),
        StepDef("to_back", 0.0, move={"mover": "pallet", "to": "back"}),
        StepDef("unload", 0.0, release=("bed",), release_bound=True),
        StepDef("fin", 1.0),
    )
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="storage", beds=beds),
        routes={"B32": route},
        tracks={"loop": TrackDef(kind="ring", positions=_POS, edges=_EDGES)},
        movers=movers,
        mover_pools={"pallet": tuple(movers)},
        demand=tuple(BeamItem(f"B32-{i + 1:03d}", "B32", release_time=0.0)
                     for i in range(n_beams)),
    )


def _mover_occ(out, mover: str) -> list:
    return [r for r in out.occupancy if r.resource == mover]


def test_bind_keeps_same_mover_for_whole_route():
    """绑定后：一条梁的占用区间只出现一台台车，且该台车被独占整段。"""
    cfg = _bind_cfg(n_pallets=2, n_beams=1, beds=1)
    out = SimulationEngine(cfg).run_replication(0)
    mv_hits = {m: _mover_occ(out, m) for m in ("pallet1", "pallet2")}
    used = [m for m, rs in mv_hits.items() if rs]
    assert len(used) == 1, f"绑定后应只用 1 台车，实际 {used}"
    rs = mv_hits[used[0]]
    assert len(rs) == 1, f"应是一段连续占用，实际 {len(rs)} 段"
    # 从登车（含 formwork/cure 之间的等待）一直到 release_bound，全程占着
    span = rs[0].end - rs[0].start
    assert span > 5.0 + 10.0, f"绑定区间应覆盖中途工序，实际 {span}"


def test_bind_second_beam_gets_other_mover():
    """两台台车 + 两条梁：各绑一台，不会两台梁共用车。"""
    cfg = _bind_cfg(n_pallets=2, n_beams=2, beds=2)
    out = SimulationEngine(cfg).run_replication(0)
    for m in ("pallet1", "pallet2"):
        assert _mover_occ(out, m), f"{m} 应被用到"
    # 同一时刻两台车不会各被两条梁同时占（cap-1 资源本身保证，这里核对没超容量）
    assert len(out.beam_times) == 2


def test_bound_mover_blocks_other_beam():
    """一台台车 + 两条梁：后一条必须等前一条 release_bound 之后才能登车。"""
    cfg = _bind_cfg(n_pallets=1, n_beams=2, beds=2)
    out = SimulationEngine(cfg).run_replication(0)
    rs = _mover_occ(out, "pallet1")
    assert len(rs) == 2, f"两条梁应各占用一段（不重叠），实际 {len(rs)}"
    rs.sort(key=lambda r: r.start)
    assert rs[0].end <= rs[1].start + 1e-9, "两段占用不能重叠（cap-1）"


def test_without_bind_pool_repicks():
    """对照：不开 bind 时仍是每步重新派工（旧行为），用来证明 bind 确实改变了行为。"""
    cfg = _bind_cfg(n_pallets=1, n_beams=1, beds=1, bind=False)
    out = SimulationEngine(cfg).run_replication(0)
    rs = _mover_occ(out, "pallet1")
    assert len(rs) == 3, f"不绑定时三次 move 各占一段，实际 {len(rs)}"


def test_bind_requires_pool():
    """bind 只能用在池名上。"""
    cfg = _bind_cfg()
    bad = StepDef("to_form", 0.0, move={"mover": "pallet1", "from": "load",
                                        "to": "form", "bind": True})
    routes = {"B32": (bad,) + tuple(cfg.routes["B32"][1:])}
    with pytest.raises(ModelConfigError, match="bind=true 只能用在移动体池上"):
        SimulationEngine(RunConfig(scenario=cfg.scenario, routes=routes,
                                   tracks=cfg.tracks, movers=cfg.movers,
                                   mover_pools=cfg.mover_pools, demand=cfg.demand))


def test_release_bound_without_bind_is_noop():
    """没绑定时 release_bound 也无害（不释放任何东西）。"""
    cfg = _bind_cfg(n_pallets=1, n_beams=1, beds=1, bind=False)
    out = SimulationEngine(cfg).run_replication(0)
    assert len(out.beam_times) == 1


def test_release_bound_rejects_move():
    """release_bound 不能和 move 同时出现。"""
    with pytest.raises(ValueError, match="release_bound 用于普通步"):
        StepDef("x", 0.0, move={"mover": "p", "to": "t"}, release_bound=True)


def test_bind_roundtrip_toml(tmp_path):
    """bind / release_bound 必须能写进 TOML 再读回来。"""
    cfg = _bind_cfg()
    cfg.to_toml_split(tmp_path)
    text = (tmp_path / "process.toml").read_text(encoding="utf-8")
    assert "bind = true" in text
    assert "release_bound = true" in text
    cfg2 = RunConfig.from_toml_split(tmp_path / "scenario.toml",
                                     tmp_path / "process.toml",
                                     tmp_path / "demand.toml")
    by_name = {s.name: s for s in cfg2.routes["B32"]}
    assert by_name["to_form"].move.get("bind") is True
    assert by_name["unload"].release_bound is True
    assert by_name["to_cure"].move == {"mover": "pallet", "to": "cure"}
    assert "release_bound" not in by_name["fin"].__dict__ or by_name["fin"].release_bound is False
