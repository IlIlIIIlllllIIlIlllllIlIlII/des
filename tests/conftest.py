"""pytest 公共 fixture / 工具。

常数节拍、紧凑梁数的工序链 + 需求构造，保证 C1/C6/C8 等需要"精确手工推算"的用例可复现。
"""
from __future__ import annotations

import pytest

from beamyard.config import RunConfig, ScenarioParams, StepDef
from beamyard.data import BeamItem


def const_route() -> dict[str, tuple[StepDef, ...]]:
    """常数节拍 B32 工序链（时长小时）：16/12/5/48/7/12/9/1/1。"""
    return {
        "B32": (
            StepDef("rebar", 16, acquire=("rebar_station",)),
            StepDef("formwork", 12, acquire=("bed", "form"), hold=("bed", "form")),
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


def make_demand(n: int, typ: str = "B32", due_h: float = 0.0) -> tuple[BeamItem, ...]:
    return tuple(
        BeamItem(f"{typ}-{i:03d}", typ, release_time=0.0, due_h=float(due_h) or None)
        for i in range(1, n + 1)
    )


def install_route() -> dict[str, tuple[StepDef, ...]]:
    """常数节拍 B32 + wait_install（等架梁）：move 后等待架梁放行存梁位，load 只管运输。"""
    base = const_route()["B32"]  # (…grout, move, load)
    return {
        "B32": tuple(base[:-2]) + (
            base[-2],  # move（占 gantry+storage，hold storage）
            StepDef("wait_install", 0.0, wait_until="install", release=("storage",)),
            StepDef("load", 1, acquire=("gantry",)),
        ),
    }


def install_run(
    n_beams: int = 4,
    install_start: float = 200.0,
    install_per_day: float = 2.0,
    **cap,
) -> RunConfig:
    """常数节拍 + wait_install + 场景级架梁节奏：engine 入口会自动补 install_h。"""
    params = {"replications": 1, "collect_detail": True,
              "completion_event": "storage", **cap}
    sc = ScenarioParams(**params).override(
        install_start=install_start, install_per_day=install_per_day)
    return RunConfig(scenario=sc, routes=install_route(), demand=make_demand(n_beams))


@pytest.fixture
def install_run_f():
    return install_run()


def const_run(
    n_beams: int = 1,
    *,
    beds: int = 1,
    form_sets: int = 1,
    concrete_placers: int = 1,
    tension_jacks: int = 1,
    grout_machines: int = 1,
    gantry_cranes: int = 1,
    storage_capacity: int = 1,
    rebar_stations: int = 2,
    completion_event: str = "ship",
) -> RunConfig:
    return RunConfig(
        scenario=ScenarioParams(
            name="const",
            rebar_stations=rebar_stations,
            beds=beds,
            form_sets=form_sets,
            concrete_placers=concrete_placers,
            tension_jacks=tension_jacks,
            grout_machines=grout_machines,
            gantry_cranes=gantry_cranes,
            storage_capacity=storage_capacity,
            replications=1,
            collect_detail=True,
            completion_event=completion_event,
        ),
        routes=const_route(),
        demand=make_demand(n_beams),
    )


@pytest.fixture
def const_route_f():
    return const_route()


@pytest.fixture
def single_const_run():
    """单梁、常数节拍、ship 口径：makespan 理论 = 16+12+5+48+7+12+9+1+1 = 111h。"""
    return const_run(1)


@pytest.fixture
def two_const_runs():
    """两梁并发常数节拍：beds=1 会串行化。

    手工排程：
      A: rebar[0,16] formwork[16,28] pour[28,33] cure[33,81] strip[81,88]
         tension[88,100] grout[100,109] move[109,110] load[110,111]
      B: 等台座至 88 → formwork[88,100] pour[100,105] cure[105,153]
         strip[153,160] tension[160,172] grout[172,181] move[181,182] load[182,183]
      makespan = 183h
    """
    return const_run(2)  # beds=1，其余默认单容量（rebar 除外=2）