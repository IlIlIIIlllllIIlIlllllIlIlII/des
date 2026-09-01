"""过程动画：frame_state 快照正确性 + GIF 渲染冒烟 + 站位图单元分配。"""
import dataclasses
import os

import pytest
from PIL import Image

from beamyard.model import SimulationEngine
from beamyard.monitor import OccRecord
from beamyard.viz import (
    _beam_colormap,
    active_occupancy,
    assign_unit_slots,
    frame_state,
    render_animation,
    render_layout_animation,
    slot_of,
)

from .conftest import const_route, const_run, make_demand


def _run_two():
    """beds=1 两梁常数路线：B32-001 [16,28] formwork；B32-002 formwork 等床 [16,100]。"""
    cfg = const_run(2)
    return cfg, SimulationEngine(cfg).run_replication(0)


def test_frame_state_two_beams_mid_steps():
    cfg, out = _run_two()
    assert out.occupancy and out.waits  # 新导出字段非空

    st = frame_state(out.steps, out.occupancy, out.waits, out.beam_times, 20.0,
                     beam_order=[d.beam_id for d in cfg.demand], max_beams=10)
    assert st["active_steps"]["B32-001"][0] == "formwork"  # [16,28] 含 20
    assert st["active_steps"]["B32-002"][0] == "formwork"  # 等床，仍在模板步
    bed_occ = [(b, s, e) for (b, s, e) in st["occ_active"]["bed"]]
    assert ("B32-001", 16.0, 88.0) in bed_occ
    assert st["queues"].get("bed", 0) >= 1                 # B32-002 排床中
    assert st["produced"] == 0
    assert st["shipped"] == 0


def test_frame_state_produced_counts_later():
    cfg, out = _run_two()
    st = frame_state(out.steps, out.occupancy, out.waits, out.beam_times, 112.0,
                     beam_order=[d.beam_id for d in cfg.demand], max_beams=10)
    assert st["produced"] == 1          # B32-001 产成于 110
    assert st["shipped"] == 1           # B32-001 装车于 111
    assert "B32-002" in st["active_steps"]


def test_render_animation_gif(tmp_path):
    cfg = const_run(4, beds=2, form_sets=2, storage_capacity=4)
    out = SimulationEngine(cfg).run_replication(0)
    p = str(tmp_path / "sim.gif")
    render_animation(cfg, out, p, fps=5, frames=12, dpi=48)
    assert os.path.getsize(p) > 1000
    im = Image.open(p)
    assert im.n_frames >= 2, "GIF 应含 ≥2 帧"


def test_gantt_tolerates_custom_step_names(tmp_path):
    """用户自定义步骤名（不在 STEP_ORDER 里）不应让甘特图崩溃。"""
    from beamyard.analyze import plot_gantt
    from beamyard.config import StepDef

    rt = const_route()
    steps = list(rt["B32"])
    steps[-1] = StepDef("my_custom_step", 1, release=("storage",),
                        acquire=("gantry",), release_at="start")
    cfg = const_run(2).__class__(
        scenario=const_run(2).scenario,
        routes={"B32": tuple(steps)},
        demand=const_run(2).demand,
    )
    out = SimulationEngine(cfg).run_replication(0)
    p = str(tmp_path / "custom.png")
    plot_gantt(out.steps, p, order=[d.beam_id for d in cfg.demand])
    assert os.path.getsize(p) > 1000


def test_utilization_curve_png(tmp_path):
    """利用率-时间曲线能渲染出非空 PNG。"""
    from beamyard.analyze import plot_utilization_curve

    cfg = const_run(4, beds=2, form_sets=2, storage_capacity=4)
    out = SimulationEngine(cfg).run_replication(0)
    p = str(tmp_path / "curve.png")
    plot_utilization_curve(out, p, caps=cfg.scenario.build_resource_capacities())
    assert os.path.getsize(p) > 1000


def test_render_animation_requires_steps(tmp_path):
    cfg = const_run(1)
    cfg = dataclasses.replace(cfg, scenario=cfg.scenario.override(collect_detail=False))
    out = SimulationEngine(cfg).run_replication(0)
    assert not out.steps
    with pytest.raises(ValueError):
        render_animation(cfg, out, str(tmp_path / "x.gif"), frames=4)


# ----------------------------------------------------------------------
# 站位图：单元编号分配（区间染色）
# ----------------------------------------------------------------------

def _bed_occ():
    return [
        OccRecord("bed", "A", 0.0, 10.0),
        OccRecord("bed", "B", 2.0, 12.0),
        OccRecord("bed", "C", 11.0, 20.0),
    ]


def test_assign_unit_slots_overlap_distinct_slots():
    assigned = assign_unit_slots(_bed_occ(), {"bed": 2})
    sl = slot_of(assigned)
    assert sl[("bed", "A", 0.0)] == 1
    assert sl[("bed", "B", 2.0)] == 2   # 与 A 重叠 -> 不同号
    assert sl[("bed", "C", 11.0)] == 1  # A 已结束(10<=11) -> 复用最小号


def test_assign_unit_slots_cap_bound():
    assigned = assign_unit_slots(_bed_occ(), {"bed": 2})
    at5 = active_occupancy(assigned, 5.0)
    assert set(at5["bed"]) == {("A", 1), ("B", 2)}          # 不重叠、不超号
    at11_5 = active_occupancy(assigned, 11.5)
    assert set(at11_5["bed"]) == {("B", 2), ("C", 1)}
    for res, entries in at5.items():
        assert len(entries) <= 2
        assert all(1 <= s <= 2 for _, s in entries)


def test_assign_unit_slots_deterministic():
    assert assign_unit_slots(_bed_occ(), {"bed": 2}) == \
        assign_unit_slots(_bed_occ(), {"bed": 2})


def test_assign_unit_slots_open_end_occupies_forever():
    occ = [OccRecord("storage", "A", 5.0, None),
           OccRecord("storage", "B", 100.0, 200.0)]
    assigned = assign_unit_slots(occ, {"storage": 2})
    sl = slot_of(assigned)
    assert sl[("storage", "A", 5.0)] == 1
    assert sl[("storage", "B", 100.0)] == 2  # A 永占 1 号，不可复用
    assert active_occupancy(assigned, 1000.0)["storage"] == [("A", 1)]


def test_beam_colormap_distinct_and_cycling():
    """每片梁独立颜色（相邻梁不同色），超过调色板长度后循环复用。"""
    cm3 = _beam_colormap(make_demand(3))
    a1 = cm3("B32-001"); a2 = cm3("B32-002"); a3 = cm3("B32-003")
    assert a1[0] != a2[0] != a3[0]
    assert all(t in ("black", "white") for _c, t in (a1, a2, a3))
    cm21 = _beam_colormap(make_demand(21))
    assert cm21("B32-021")[0] == cm21("B32-001")[0]  # 第 21 片循环回第 1 个颜色


def test_slot_of_consistent_with_frame_state():
    cfg = const_run(4, beds=2, form_sets=2, storage_capacity=4)
    out = SimulationEngine(cfg).run_replication(0)
    caps = cfg.scenario.build_resource_capacities()
    assigned = assign_unit_slots(out.occupancy, caps)
    sl = slot_of(assigned)
    order = [d.beam_id for d in cfg.demand]
    for t in (5.0, 30.0, 80.0, 150.0):
        occ_active = frame_state(out.steps, out.occupancy, out.waits,
                                 out.beam_times, t, beam_order=order)["occ_active"]
        for res, entries in active_occupancy(assigned, t).items():
            frame_beams = {b for (b, _s, _e) in occ_active.get(res, [])}
            assert {b for (b, _s) in entries} == frame_beams, f"t={t} {res} 不一致"


# ----------------------------------------------------------------------
# 站位图：渲染冒烟
# ----------------------------------------------------------------------

def test_render_layout_animation_gif(tmp_path):
    cfg = const_run(4, beds=2, form_sets=2, storage_capacity=4)
    out = SimulationEngine(cfg).run_replication(0)
    p = str(tmp_path / "layout.gif")
    render_layout_animation(cfg, out, p, fps=5, frames=12, dpi=48)
    assert os.path.getsize(p) > 1000
    assert Image.open(p).n_frames >= 2


def test_render_layout_animation_large_storage(tmp_path):
    cfg = const_run(6, beds=2, form_sets=2, storage_capacity=20)  # 触发折行 12+8
    out = SimulationEngine(cfg).run_replication(0)
    p = str(tmp_path / "big.gif")
    render_layout_animation(cfg, out, p, fps=4, frames=8, dpi=40)
    assert os.path.getsize(p) > 1000


def test_render_layout_animation_without_detail(tmp_path):
    """站位图只用占用/等待记录，collect_detail=False 也能出图（gantt 版不能）。"""
    cfg = const_run(4, beds=2, form_sets=2, storage_capacity=4)
    cfg = dataclasses.replace(cfg, scenario=cfg.scenario.override(collect_detail=False))
    out = SimulationEngine(cfg).run_replication(0)
    assert not out.steps
    p = str(tmp_path / "nodetail.gif")
    render_layout_animation(cfg, out, p, fps=4, frames=8, dpi=40)
    assert os.path.getsize(p) > 1000