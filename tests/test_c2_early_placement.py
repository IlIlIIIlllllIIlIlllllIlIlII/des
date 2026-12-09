"""C2：第一个骨架（底板）可以在自己的分支里先拿台座/模板、吊到模板位、
释放底板胎架；join 只等剩下的绑扎。

验收：
  · 底板胎架在顶板绑扎结束前就释放；
  · 顶板胎架一直占到顶板吊走；
  · 台座/模板位由底板分支交给主路线，主路线继续用同一个台座吊顶板；
  · 两个骨架最后 assemble 并入主梁。
"""
from __future__ import annotations

from beamyard.config import MoverDef, RunConfig, ScenarioParams, StepDef, TrackDef
from beamyard.data import BeamItem
from beamyard.model import SimulationEngine

_TOP = "flow_c2/art_top"
_BOT = "flow_c2/art_bottom"


def _cfg() -> RunConfig:
    top = StepDef("bind_top", 3.0, acquire=("top_jig", "crew"),
                  hold=("top_jig",), at="jig_t",
                  load=_TOP, produces_loads=(_TOP,))
    bottom = StepDef("bind_bottom", 1.0, acquire=("bottom_jig", "crew"),
                     hold=("bottom_jig",), at="jig_b",
                     load=_BOT, produces_loads=(_BOT,))
    bottom_route = (
        bottom,
        StepDef("pallet_to_form", 0.0,
                move={"mover": "pallet_pool", "to": ["form"],
                      "bind": True, "occupy": True}),
        StepDef("hoist_cage_1", 0.0,
                move={"mover": "g1", "from_bound": True, "to_bound": True},
                load=_BOT),
        StepDef("release_jig_1", 0.0, release=("bottom_jig",)),
    )
    route = (
        StepDef("fork", 0.0, parallel=("top", "bottom"),
                hand_off=("top_jig",),
                hand_off_bound=("pallet_pool", "form")),
        StepDef("hoist_cage_2", 0.0,
                move={"mover": "g1", "from_bound": True, "to_bound": True},
                load=_TOP),
        StepDef("release_jig_2", 0.0, release=("top_jig",)),
        StepDef("assemble", 0.0, at="form", consumes_loads=(_BOT, _TOP)),
        StepDef("done", 1.0),
    )
    return RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True, completion_event="storage",
            storage_capacity=0, gantry_cranes=0,
            extra_resources={"top_jig": 1, "bottom_jig": 1, "crew": 2,
                             "form": 1}),
        routes={"B32": route},
        parallel={"B32": {"top": (top,), "bottom": bottom_route}},
        tracks={
            "ptrack": TrackDef(kind="path", positions=("start", "form"),
                               edges={"start-form": 10.0}),
            "gtrack": TrackDef(kind="path", positions=("jig_t", "jig_b", "form"),
                               edges={"jig_t-jig_b": 10.0, "jig_b-form": 10.0}),
        },
        movers={
            "p1": MoverDef(track="ptrack", start="start", speed=10.0),
            "g1": MoverDef(track="gtrack", start="jig_b", speed=10.0),
        },
        mover_pools={"pallet_pool": ("p1",)},
        artifacts={_TOP: {"label": "顶板骨架", "kind": "product"},
                   _BOT: {"label": "底板骨架", "kind": "product"}},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )


def _end(out, res: str) -> float:
    ends = [r.end for r in out.occupancy
            if r.resource == res and r.beam_id == "B32-001"]
    assert ends, f"{res} 没有占用记录"
    return max(ends)


def test_bottom_jig_released_before_top_binding_finishes():
    out = SimulationEngine(_cfg()).run_replication(0)
    # 顶板绑扎 3h 才结束；底板胎架应在那之前就释放（约 1h + 移台座/吊运）。
    assert _end(out, "bottom_jig") < 3.0, (
        f"底板胎架应在顶板绑扎结束前释放，实际 {_end(out, 'bottom_jig')}")
    # 顶板胎架一直占到顶板吊走（>3h）。
    assert _end(out, "top_jig") > 3.0, (
        f"顶板胎架应占到顶板吊走，实际 {_end(out, 'top_jig')}")
    # 两个骨架都被消耗。
    acts = {(e.load_id, e.action) for e in out.loads if e.load_id in (_TOP, _BOT)
            or e.load_id.endswith(_TOP) or e.load_id.endswith(_BOT)}
    lid_t = "B32-001:" + _TOP
    lid_b = "B32-001:" + _BOT
    assert (lid_t, "consumed") in acts and (lid_b, "consumed") in acts


def test_pallet_bound_handed_off_to_main_route():
    cfg = _cfg()
    out = SimulationEngine(cfg).run_replication(0)
    # 台座/模板位是底板分支拿的；主路线能继续用它吊顶板，说明 bound 交接成功。
    top_attaches = [e for e in out.loads
                    if e.load_id == "B32-001:" + _TOP and e.action == "attach"]
    assert top_attaches, "顶板骨架没有被龙门吊吊起"
    assert top_attaches[0].carrier == "g1"


def test_c2_toml_roundtrip(tmp_path):
    cfg = _cfg()
    cfg.to_toml_split(tmp_path)
    text = (tmp_path / "process.toml").read_text(encoding="utf-8")
    assert "hand_off_bound = ['pallet_pool', 'form']" in text
    back = RunConfig.from_toml_split(tmp_path / "scenario.toml",
                                     tmp_path / "process.toml",
                                     tmp_path / "demand.toml")
    fork = {s.name: s for s in back.routes["B32"]}["fork"]
    assert fork.hand_off_bound == ("pallet_pool", "form")
    out = SimulationEngine(back).run_replication(0)
    assert out.beam_times == SimulationEngine(cfg).run_replication(0).beam_times


def test_pool_name_is_allowlist_not_required_handle():
    """line_buffer 领台座不占池槽：hand_off_bound 里的池名只放行成员，不要求交回池句柄。"""
    eng = SimulationEngine(_cfg())
    assert set(eng._required_bound({"pallet_pool", "form"})) == {"form"}
