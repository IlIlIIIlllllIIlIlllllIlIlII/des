"""trace 契约：轨道段的行程信息由**引擎直接给出**，不由回放反推。

背景（`godot/TODO.md` 第 12 条）：回放原来有两层"反推" ——

- 靠 `current_step(beam, t_in)`「这一刻梁处在哪个工序区间」**猜腿名**，据此标空驶腿；
- 靠「这一段的起点 == 上一段的终点」**还原走向**（段键与方向无关，键里的 a-b 是规范序）。

两者都是反推，猜错就会把空车画成载着梁（第 11 条那个 bug 就死在这条缝里）。
trace v2 起 `occ_acquire` 直接带 `step` / `frm` / `to`，回放只读不猜。

**trace v3**（TODO 第 13 条第 2 步）再拿掉最后一处名字装饰：腿名变成**裸步名**，
"空不空"改由显式 `dh` 字段说（段事件与 beam_step 事件都带）—— 引擎本来就知道
（`Leg.kind`），不该让回放 `contains("@")` 从名字里解析回来。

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
    assert trace["meta"]["version"] >= 5, (
        "trace 版本 < 5：段事件缺 `mover`、荷载缺 `load_placed` —— "
        "回放只好按老办法反推（丢段 / 把梁画错地方），见 TODO 第 13 条")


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


def test_leg_name_is_bare_and_deadhead_is_a_field(trace):
    """腿名是**裸步名**；"空不空"归 `dh` 字段，不是名字后缀。

    在此之前空驶腿靠 `to_truck@空驶` 这种**名字装饰**表达，回放得 `contains("@")`
    解析回来 —— 把物理事实编码进显示格式，于是同一个事实被反推三遍
    （TODO 第 13 条）。引擎本来就知道（`Leg.kind`），现在直接报字段。
    """
    segs = _segments(trace)
    assert segs, "样例里没有任何轨道段行程（用例失去意义，检查数据集）"
    bad = sorted({str(e["step"]) for e in segs if "@" in str(e["step"])})
    assert not bad, f"腿名里还剩 `@` 装饰（第 2 步要把它从线格式里拿掉）：{bad}"
    dh = [e for e in segs if e.get("dh")]
    assert dh, "样例里没有空驶腿（用例失去意义，检查数据集）"
    assert any(not e.get("dh") for e in segs), "没有载运腿"


def test_step_events_carry_deadhead_field(trace):
    """beam_step 事件同样带 `dh` —— 工序面板靠它显示「装车·空驶」。

    只看段事件不够：面板读的是 `beam_step_*`，腿名一去后缀，不带 `dh` 就再也
    分不出空驶腿了（那一条腿的标签会退化成裸的「装车」）。
    """
    starts = [e for e in trace["events"] if e["type"] == "beam_step_start"]
    assert starts, "样例里没有 beam_step_start（用例失去意义）"
    assert any(e.get("dh") for e in starts), "beam_step_start 里没有一条空驶腿"
    bad = sorted({str(e["step"]) for e in starts if "@" in str(e["step"])})
    assert not bad, f"beam_step 的腿名里还剩 `@` 装饰：{bad}"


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
