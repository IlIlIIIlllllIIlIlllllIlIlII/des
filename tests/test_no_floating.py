"""不变量：梁不能"悬空"。

一片梁一旦**上了某个载体**（胎架上 / 台座车上 / 某个工位站上 / 存梁位上），
到它装车（或时间轴结束）为止，**任何时刻手里至少得有一个载体**。
一旦出现"手里什么都没有"的空档，说明工序链写错了 —— 回放里就是"梁凭空消失"。

2026-09 实测踩到的三个 bug 全属这一类：
  - 梁在 1# 模板做完前半段、登车却绑到 2# 线的台座（登车太晚，中间那段时间它只占着
    `bed` 这个**抽象槽位**，不是物理载体）；
  - 并行绑扎子步放掉胎架后，`hold_jigs` 重新申请时被别的梁按 FIFO 抢走 → 悬空 11.5h；
  - 登车瞬时完成，胎架 0 时长地占了一下（胎架格一直暗着）。
肉眼从回放里发现这类问题很费劲，所以固化成本测试。
"""
from __future__ import annotations

import pytest

from beamyard.config import RunConfig, ScenarioParams, StepDef, TrackDef, MoverDef
from beamyard.data import BeamItem
from beamyard.model import SimulationEngine

# 工艺/设备类资源：它们是"占用名额"，不代表梁在哪 —— 不算载体
_NON_CARRIER = {
    "rebar_station", "rebar_crew", "concrete_placer",
    "tension_jack", "grout_machine", "gantry",
}


def carrier_keys(cfg: RunConfig) -> set[str]:
    """载体 = 移动体 + 轨道上的节点（工位站/存梁位…）+ 其它自定义资源（胎架等）。

    `bed` / `form` / `storage` 这类**扁平容量池**不算载体 —— 只有数量、没有"在哪"。
    """
    keys: set[str] = set(cfg.movers)
    for td in cfg.tracks.values():
        keys.update(str(p) for p in td.positions)
    keys.update(
        f"{name}:{a}-{b}" for name, td in cfg.tracks.items() for a, b in
        (lambda n: [(td.positions[i], td.positions[(i + 1) % n]) for i in range(n)])(len(td.positions))
    )
    keys.difference_update(k for k in list(keys) if ":" in k)   # 段键不是载体
    for k in cfg.scenario.extra_resources:
        if k not in _NON_CARRIER:
            keys.add(str(k))
    return keys


def floating_report(cfg: RunConfig, rep: int = 0) -> list[str]:
    """跑一次复现，返回所有的"悬空"片段描述（空 = 合格）。"""
    out = SimulationEngine(cfg).run_replication(rep)
    carriers = carrier_keys(cfg)
    ship = {b: s for b, _p, s in out.beam_times}

    # (t, 是否释放, beam, resource)：同一时刻**先释放后获取**（SimPy 的真实语义）
    events = []
    for r in out.occupancy:
        events.append((r.start, 1, r.beam_id, r.resource))
        events.append((r.end if r.end is not None else out.makespan_h, 0, r.beam_id, r.resource))
    events.sort(key=lambda e: (e[0], e[1]))

    held: dict[str, set] = {}
    started: set[str] = set()        # 已经"上过载体"的梁
    bad: list[str] = []
    gap_start: dict[str, float] = {}

    # 逐个**时刻**检查（同一时刻的事件全部应用完再看）——
    # 否则"这一刻先释放、下一刻同一瞬间就获取"会被误报成空档。
    i, n = 0, len(events)
    while i < n:
        t = events[i][0]
        touched: set[str] = set()
        j = i
        while j < n and events[j][0] == t:
            _, is_acq, beam, res = events[j]
            hs = held.setdefault(beam, set())
            hs.add(res) if is_acq else hs.discard(res)
            touched.add(beam)
            j += 1
        for beam in touched:
            limit = ship.get(beam, out.makespan_h)
            if t >= limit:            # 已经装车/收尾，手里空着是正常的
                continue
            if held[beam] & carriers:
                if beam in gap_start:
                    bad.append(f"{beam}: {gap_start.pop(beam):.4f}~{t:.4f}h 手里没有任何载体")
                started.add(beam)
            elif beam in started and beam not in gap_start:
                gap_start[beam] = t
        i = j
    for beam, t0 in gap_start.items():
        bad.append(f"{beam}: {t0:.4f}~{ship.get(beam, out.makespan_h):.4f}h 手里没有任何载体")
    return bad


# ---------------------------------------------------------------------------
# 正例：仓库里的样例数据集必须合格
# ---------------------------------------------------------------------------

def test_demo_dataset_has_no_floating_beam():
    from pathlib import Path
    root = Path(__file__).resolve().parents[1] / "config" / "raceway_demo"
    if not (root / "process.toml").exists():
        pytest.skip("样例数据集不在（config/raceway_demo）")
    cfg = RunConfig.from_toml_split(
        root / "scenario.toml", root / "process.toml", root / "demand.toml")
    bad = floating_report(cfg)
    assert not bad, "样例里有梁悬空：\n  " + "\n  ".join(bad)


# ---------------------------------------------------------------------------
# 反例：把"登车"推迟到装模之后（就是当初那个 bug）必须被抓出来
# ---------------------------------------------------------------------------

_POS = ("p1", "f1f", "cure1")
_EDGES = {"p1-f1f": 10.0, "f1f-cure1": 20.0, "cure1-p1": 30.0}


def _cfg(*, board_first: bool) -> RunConfig:
    """board_first=True 是正确顺序（绑扎占胎架→登车→拆模→放胎架）；False 复刻当初的错。"""
    board = StepDef("board", 0.0, move={"mover": "pallet", "to": ["f1f"], "bind": True,
                                        "occupy": True})
    early = (
        StepDef("rebar_bind", 5.0, acquire=("jig", "rebar_crew"), hold=("jig",)),
        board,
        StepDef("formwork", 5.0),
        StepDef("release_jigs", 0.0, release=("jig",)),
    )
    late = (
        StepDef("rebar_bind", 5.0, acquire=("jig", "rebar_crew"), hold=("jig",)),
        # 错：先放掉胎架、把装模做完，最后才登车 —— 中间那段时间梁手里什么都没有
        StepDef("release_jigs", 0.0, release=("jig",)),
        StepDef("formwork", 5.0),
        board,
    )
    tail = (
        StepDef("cure", 5.0),
        StepDef("fin", 0.0, release_bound=True, release_slot=True),
    )
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="storage", beds=1,
                                extra_resources={"jig": 1, "f1f": 1, "cure1": 1,
                                                 "rebar_crew": 1}),
        routes={"B32": (early if board_first else late) + tail},
        tracks={"ring": TrackDef(kind="ring", positions=_POS, edges=_EDGES)},
        movers={"p1": MoverDef(track="ring", start="p1", speed=2.0)},
        mover_pools={"pallet": ("p1",)},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )


def test_checker_accepts_correct_order():
    assert floating_report(_cfg(board_first=True)) == []


def test_checker_catches_late_boarding():
    bad = floating_report(_cfg(board_first=False))
    assert bad, "把登车推迟到装模之后，检查器应当报出悬空"
    assert "B32-001" in bad[0]
