"""trace 契约：轨道段的行程信息由**引擎直接给出**，不由回放反推。

背景（`godot/TODO.md` 第 12 条）：回放原来有两层"反推" ——

- 靠 `current_step(beam, t_in)`「这一刻梁处在哪个工序区间」**猜腿名**，据此标空驶腿；
- 靠「这一段的起点 == 上一段的终点」**还原走向**（段键与方向无关，键里的 a-b 是规范序）。

两者都是反推，猜错就会把空车画成载着梁（第 11 条那个 bug 就死在这条缝里）。
trace v2 起 `occ_acquire` 直接带 `step` / `frm` / `to`，回放只读不猜。

本测试锁住这个契约：少了字段，回放会**静默**画错方向与载运关系，必须当场挡下来。
"""
from __future__ import annotations

from pathlib import Path

import pytest

from beamyard.config import RunConfig
from beamyard.model import SimulationEngine
from beamyard.trace import build_trace

_DEMO = Path(__file__).resolve().parents[1] / "config" / "raceway_demo"


@pytest.fixture(scope="module")
def trace() -> dict:
    if not (_DEMO / "process.toml").exists():
        pytest.skip("样例数据集不在（config/raceway_demo）")
    cfg = RunConfig.from_toml_split(
        _DEMO / "scenario.toml", _DEMO / "process.toml", _DEMO / "demand.toml")
    return build_trace(cfg, SimulationEngine(cfg).run_replication(0))


def _segments(trace: dict) -> list[dict]:
    """轨道段行程 = 资源键带 ":" 的 occ_acquire 事件。"""
    return [e for e in trace["events"]
            if e["type"] == "occ_acquire" and ":" in str(e.get("resource", ""))]


def test_trace_version_supports_explicit_segments(trace):
    assert trace["meta"]["version"] >= 2, (
        "trace 版本 < 2：轨道段没有 step/frm/to，回放只能反推")


def test_every_segment_carries_leg_and_direction(trace):
    segs = _segments(trace)
    assert segs, "样例里没有任何轨道段行程（用例失去意义，检查数据集）"
    for e in segs:
        assert e.get("step"), f"{e}：段事件没有腿名"
        assert e.get("frm") and e.get("to"), f"{e}：段事件没有方向"
        # frm/to 必须正好是该段键的两个端点（方向有向，但两端集合一致）
        a, b = str(e["resource"]).split(":", 1)[1].split("-")
        assert {e["frm"], e["to"]} == {a, b}, (
            f"{e}：方向 {e['frm']}->{e['to']} 与段键 {a}-{b} 对不上")


def test_leg_name_is_consistent_with_deadhead_marking(trace):
    """腿名带 `@` 即空驶腿 —— 回放靠它不给空车上梁的颜色。"""
    dh = [e for e in _segments(trace) if "@" in str(e["step"])]
    assert dh, "样例里没有空驶腿（用例失去意义，检查数据集）"
    # 载运腿与空驶腿必须能区分开；两类都要存在
    assert any("@" not in str(e["step"]) for e in _segments(trace)), "没有载运腿"


def test_segments_within_a_leg_chain_head_to_tail(trace):
    """同一条腿内相邻两段必须首尾相接。

    这曾经是回放"还原走向"所依赖的不变量（移动体连续地走）。现在方向由引擎给出，
    于是它可以反过来当**断言**用：引擎报出来的方向如果不自洽，这里立刻报。
    """
    groups: dict[tuple[str, str], list[dict]] = {}
    for e in _segments(trace):
        groups.setdefault((e["beam"], e["step"]), []).append(e)

    checked = 0
    for (beam, step), es in groups.items():
        es.sort(key=lambda e: e["t"])
        for prev, cur in zip(es, es[1:]):
            assert prev["to"] == cur["frm"], (
                f"{beam} 的 {step} 腿里接不上："
                f"{prev['resource']} 走到 {prev['to']}，下一段却从 {cur['frm']} 出发")
            checked += 1
    assert checked > 0, "样例里没有跨多段的腿（用例失去意义，检查数据集）"
