"""C11 两步持有模式：绑扎工位被占住，直到钢筋笼吊装上台才让位。

现场：绑完的钢筋笼要放到台座上、让出绑扎工位，才能绑下一个。
表驱动表达：rebar(acquire+hold 工位) → cage_to_bed(acquire 台座→hold 台座→release 工位)。

手推（常数节拍 rebar16/cage_to_bed1，beds=1，rebar_stations=1，2 梁）：
  A: rebar[0,16] cage_to_bed[16,17](占床) formwork[17,29] ... strip[82,89] 释放床
  B: 等工位到 17 → rebar[17,33] → cage_to_bed 等床至 89（期间继续占工位）→ [89,90] 吊装、90 让位
  断言：B 的 rebar 起始==17；B 的工位占用终点==90（=cage_to_bed 结束，即吊装上台才让位）。
"""
from beamyard.config import RunConfig, ScenarioParams, StepDef
from beamyard.data import BeamItem
from beamyard.model import SimulationEngine


def _two_step_route():
    return {
        "B32": (
            StepDef("rebar", 16, acquire=("rebar_station",), hold=("rebar_station",)),
            StepDef("cage_to_bed", 1, acquire=("bed",), hold=("bed",),
                    release=("rebar_station",)),
            StepDef("formwork", 12, acquire=("form",), hold=("form",)),
            StepDef("pour", 5, acquire=("concrete_placer",)),
            StepDef("cure", 48),
            StepDef("strip", 7, release=("bed", "form")),
            StepDef("tension", 12, acquire=("tension_jack",)),
            StepDef("grout", 9, acquire=("grout_machine",)),
            StepDef("move", 1, acquire=("gantry", "storage"), hold=("storage",)),
            StepDef("load", 1, release=("storage",), acquire=("gantry",),
                    release_at="start"),
        ),
    }


def _run():
    cfg = RunConfig(
        scenario=ScenarioParams(
            rebar_stations=1, beds=1, form_sets=2, replications=1,
            collect_detail=True, completion_event="ship",
        ),
        routes=_two_step_route(),
        demand=(BeamItem("B32-001", "B32"), BeamItem("B32-002", "B32")),
    )
    return cfg, SimulationEngine(cfg).run_replication(0)


def _step(out, beam, name):
    hits = [r for r in out.steps if r.beam_id == beam and r.step == name]
    assert hits, f"{beam} 没有 {name} 步记录"
    return hits[0]


def test_c11_station_held_until_cage_placed():
    cfg, out = _run()
    # A：吊装 16→17，让出工位（step.start = 请求时刻，含等待）
    a_ctb = _step(out, "B32-001", "cage_to_bed")
    assert (a_ctb.start, a_ctb.end) == (16.0, 17.0)
    # B：rebar 0 发起请求排队、17 拿到工位后绑扎 17-33（占用起点见 test2）
    b_rebar = _step(out, "B32-002", "rebar")
    assert b_rebar.end == 33.0, f"B 绑扎应 17-33 完成，实际 end={b_rebar.end}"
    # B：33 起等床（期间继续占工位）→ 89 上床 → 90 吊装完让位
    b_ctb = _step(out, "B32-002", "cage_to_bed")
    assert (b_ctb.start, b_ctb.end) == (33.0, 90.0)


def test_c11_rebar_station_occupancy_ends_at_cage_place():
    cfg, out = _run()
    recs = [o for o in out.occupancy
            if o.resource == "rebar_station" and o.beam_id == "B32-002"]
    assert len(recs) == 1
    occ = recs[0]
    # 工位从绑扎开始(17)一直占住，到吊装上台结束(90)才释放
    assert (occ.start, occ.end) == (17.0, 90.0), \
        f"B 工位占用应 [17,90]，实际 [{occ.start},{occ.end}]"
    # A 的工位则正常在吊装后让位 [0,17]
    occ_a = [o for o in out.occupancy
             if o.resource == "rebar_station" and o.beam_id == "B32-001"][0]
    assert (occ_a.start, occ_a.end) == (0.0, 17.0)


def test_c11_two_step_route_acyclic_and_completes():
    cfg, out = _run()
    assert len(out.beam_times) == 2  # 全部完成，未触发死锁/无环检查
    assert out.beam_times[0][2] == 112.0  # A 装车完成
    assert out.beam_times[1][2] == 185.0  # B 装车完成