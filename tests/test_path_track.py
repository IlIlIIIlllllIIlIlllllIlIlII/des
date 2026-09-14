"""kind='path'：开放轨（直线，可往返）。

现场：龙门吊沿**一条直线轨**来回走 —— 不是环。以前只能把直线轨硬掰成"环 + _r 副本"，
结果同一个物理位置有两个节点，移动体只能在两端那两条 1 米边处换道：
目标在环顺序里靠前时不会"掉头走近路"，只能绕一整圈（实测龙门吊空驶多绕 16 段）。

path 轨：只有相邻边、**没有末位→首位的闭环边**，移动体两个方向取较短的一侧。
"""
from __future__ import annotations

import pytest

from beamyard.config import (
    RunConfig, ScenarioParams, StepDef, TrackDef, MoverDef,
)
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine

# 一条直线轨：A ——10m—— B ——100m—— C
_POS = ("A", "B", "C")
_EDGES = {"A-B": 10.0, "B-C": 100.0}          # path：不给 C-A
_RING_EDGES = {"A-B": 10.0, "B-C": 100.0, "C-A": 1000.0}   # 环：多一条很长的闭环边


def _cfg(moves: tuple, *, kind: str = "path", start: str = "C") -> RunConfig:
    steps = tuple(StepDef(f"m{i}", 0.0, move={"mover": "m", "to": to})
                  for i, to in enumerate(moves))
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="storage"),
        routes={"B32": steps},
        tracks={"t": TrackDef(kind=kind, positions=_POS,
                              edges=dict(_EDGES if kind == "path" else _RING_EDGES))},
        movers={"m": MoverDef(track="t", start=start, speed=1.0)},   # 1 m/s = 3600 m/h
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )


def _meters(cfg: RunConfig) -> float:
    """移动体累计走行米数（一次都没走时 mover_stats 里没有这个键 → 0）。"""
    out = SimulationEngine(cfg).run_replication(0)
    return out.mover_stats.get("m", (0, 0.0, 0.0))[1]


# ---------------------------------------------------------------------------
# 语法/校验
# ---------------------------------------------------------------------------

def test_path_does_not_require_wrap_edge():
    """path 轨**不需要**"末位→首位"的闭环边（这正是它跟 ring 的区别）。"""
    assert _meters(_cfg(("A",), kind="path")) == pytest.approx(110.0)


def test_ring_still_requires_wrap_edge():
    """ring 轨少给闭环边 → 报错（老规矩不变）。"""
    with pytest.raises(ValueError, match="缺边长度"):
        RunConfig(
            scenario=ScenarioParams(),
            tracks={"t": TrackDef(kind="ring", positions=_POS, edges={"A-B": 10.0, "B-C": 100.0})},
        ).track_forward_edges("t")


def test_unknown_kind_rejected():
    with pytest.raises(ValueError, match="kind='ring'\\|'path'"):
        TrackDef(kind="line", positions=_POS, edges={"A-B": 1.0})


# ---------------------------------------------------------------------------
# 走行方向
# ---------------------------------------------------------------------------

def test_path_takes_shorter_side():
    """C→A：直线轨直接往回走 110m；环则要绕那条 1000m 的闭环边。"""
    assert _meters(_cfg(("A",), kind="path")) == pytest.approx(110.0)
    assert _meters(_cfg(("A",), kind="ring")) == pytest.approx(1000.0)


def test_path_short_hop():
    """B→A 只有 10m（就近走）。"""
    assert _meters(_cfg(("A",), kind="path", start="B")) == pytest.approx(10.0)


def test_path_back_and_forth():
    """来回走：C→A→C 累计 220m（去 110、回 110）。"""
    assert _meters(_cfg(("A", "C"), kind="path")) == pytest.approx(220.0)


def test_path_stays_at_target():
    """已经在目标点上 → 不走（0 米）。"""
    assert _meters(_cfg(("C",), kind="path")) == pytest.approx(0.0)


# ---------------------------------------------------------------------------
# 段键
# ---------------------------------------------------------------------------

def test_path_segment_key_is_direction_independent():
    """直线轨同一条物理段的两个方向必须互斥（否则对撞），所以段键与方向无关。"""
    cfg = _cfg(("A",))
    assert cfg.segment_key("t", "B", "A") == cfg.segment_key("t", "A", "B")
    # 环轨保持原来的有向键（跑道的段是有向的）
    ring = _cfg(("A",), kind="ring")
    assert ring.segment_key("t", "B", "A") != ring.segment_key("t", "A", "B")


def test_path_registry_has_one_key_per_physical_segment():
    cfg = _cfg(("A",))
    caps = cfg.full_capacity_registry()
    segs = [k for k in caps if k.startswith("t:")]
    assert sorted(segs) == ["t:A-B", "t:B-C"]     # 2 条物理段，不是 4 个方向


def test_path_roundtrip_toml(tmp_path):
    """kind='path' 必须能写进 TOML 再读回来。"""
    cfg = _cfg(("A",))
    cfg.to_toml_split(tmp_path)
    text = (tmp_path / "process.toml").read_text(encoding="utf-8")
    assert "kind = 'path'" in text
    cfg2 = RunConfig.from_toml_split(tmp_path / "scenario.toml",
                                     tmp_path / "process.toml",
                                     tmp_path / "demand.toml")
    assert cfg2.tracks["t"].kind == "path"
    assert _meters(cfg2) == pytest.approx(110.0)
