"""荷载（被搬运的实体）的不变量 —— godot/TODO.md 第 13 条。

第 13 条之前，"被搬的是什么、此刻在哪"**不是数据**：
  · 位置靠 `model._beam_location()` 扫 `held`/`bound` **现算**出来；
  · "车上有没有载着东西"被编码进**腿名字符串**（带不带 `@空驶`），回放再解析一遍。
同一个物理事实被反推三遍 —— 第 11 条那个 bug（回放里装车没有吊运动作）就死在这条缝里：
引擎的记账没错，错的是"从记账反推取件点"的规则，而回放侧又是另一套反推。

现在引擎里有一份显式的 `Load`，写入口只有 `_attach` / `_detach` 两处。本文件锁住：

1. **事件严格交替、名字都是真的**：attach 一定指名一台已定义的移动体、
   detach 一定给落点，attach/detach 交替出现（不会连着上两次车）；
2. **投影**：`Load` 是占用账本的**投影**、不是第二本账 ——
   记着 carrier=M，那一刻就必须真的占着 M。
   两本账一旦各说各话，回放就会画出引擎没发生过的事（第 11 条）；
3. **取件点不再反推**：荷载在移动体够不着的地方时**直接报错**，
   不静默退回"从当前位置出发" —— 静默做错事正是这个 bug 藏了几百小时的原因。
"""
from __future__ import annotations

from pathlib import Path

import pytest

from beamyard.config import RunConfig, ScenarioParams, StepDef, TrackDef, MoverDef
from beamyard.data import BeamItem
from beamyard.model import ModelConfigError, SimulationEngine

_DEMO = Path(__file__).resolve().parents[1] / "config" / "raceway_demo"


@pytest.fixture(scope="module")
def demo():
    if not (_DEMO / "process.toml").exists():
        pytest.skip("样例数据集不在（config/raceway_demo）")
    cfg = RunConfig.from_toml_split(
        _DEMO / "scenario.toml", _DEMO / "process.toml", _DEMO / "demand.toml")
    return cfg, SimulationEngine(cfg).run_replication(0)


def _by_load(out) -> dict[str, list]:
    per: dict[str, list] = {}
    for e in out.loads:
        per.setdefault(e.load_id, []).append(e)
    return per


# ---------------------------------------------------------------------------
# 1. 事件严格交替，且名字都是真的
# ---------------------------------------------------------------------------

def test_load_events_alternate_and_name_real_things(demo):
    """attach/detach 交替；carrier 是已定义的移动体；node 是真实轨道节点。

    交替这条不是形式要求 —— 它保证"谁载着它"能**直接读**出来：
    在这两个事件之间。以前得靠腿名字符串反推。
    """
    cfg, out = demo
    nodes = {str(p) for td in cfg.tracks.values() for p in td.positions}
    movers = set(cfg.movers)

    per = _by_load(out)
    assert per, "样例里一个荷载事件都没有（用例失去意义）"

    checked = 0
    for load_id, evs in per.items():
        assert evs[0].action == "attach", f"{load_id}: 第一件事应该是上车，不是下车"
        assert evs[-1].action == "detach", f"{load_id}: 最后应该落了地（装车）"
        for i, e in enumerate(evs):
            if i:
                assert evs[i - 1].action != e.action, (
                    f"{load_id}: {e.t:.3f}h 连着两次 {e.action} —— "
                    f"换载体必须先脱旧车，否则消费侧又得自己推")
            if e.action == "attach":
                assert e.carrier in movers, (
                    f"{load_id}: {e.t:.3f}h 上的是 {e.carrier!r}，不是已定义的移动体")
                assert e.carrier is not None
            else:
                assert e.carrier is None, f"{load_id}: detach 不该带 carrier"
                assert e.node is not None, f"{load_id}: detach 必须给落点"
            if e.node is not None:
                assert e.node in nodes, (
                    f"{load_id}: {e.t:.3f}h 的 {e.node!r} 不是任何轨道上的节点")
            checked += 1
    assert checked > 0


# ---------------------------------------------------------------------------
# 2. 投影：Load 是占用账本的投影，不是第二本账
# ---------------------------------------------------------------------------

def test_load_is_a_projection_of_the_occupancy_ledger(demo):
    """记着"被 M 载着"，那一刻就必须真的占着 M。

    这条是第 13 条的地基：`Load` 只**记账**、不仲裁 —— 谁拿到车仍只由 simpy 的
    cap-1 资源说了算，荷载记的必须是结果。两本账一旦各说各话，回放画的就是
    引擎没发生过的事。`_attach` 在**载运腿开头**、而移动体的 `occ_acquire` 更早
    （本步一开始就独占），所以每一刻都成立。
    """
    cfg, out = demo
    occ: dict[tuple[str, str], list] = {}
    for o in out.occupancy:
        occ.setdefault((o.resource, o.beam_id), []).append(o)

    def holds(beam: str, res: str, t: float) -> bool:
        for o in occ.get((res, beam), ()):
            end = o.end if o.end is not None else out.makespan_h
            if o.start - 1e-9 <= t <= end + 1e-9:
                return True
        return False

    checked = 0
    for e in out.loads:
        if e.action != "attach":
            continue
        assert holds(e.load_id, e.carrier, e.t), (
            f"{e.load_id}: {e.t:.3f}h 记着上了 {e.carrier}，"
            f"但它那一刻并没占着 {e.carrier} —— 荷载与占用账本对不上了")
        checked += 1
    assert checked > 0, "样例里没有 attach 事件（用例失去意义）"


# ---------------------------------------------------------------------------
# 3. 第 11 条的回归：取件点 = 本梁自己那个存梁位
# ---------------------------------------------------------------------------

def test_recorded_pickup_matches_the_leg_actually_travelled(demo):
    """荷载上记的取件点，必须和引擎**真正走的那条腿**的起点一致。

    第 11 条的病根就是这两边对不上：荷载（当时是靠 `held`/`bound` 反推的）算出一个
    取件点，引擎按另一套规则落地走行 —— 于是回放里"梁从台座上凭空消失、
    龙门吊却出现在装车位"（8 片里 3 片从别的存梁位开过去、5 片零长度瞬移）。

    这里断言的是**两种表示的一致性**，而不是某一种自己的正确性：
    attach 事件的 `node`（荷载记的取件点）== 该梁在该移动体轨道上、载运腿的第一段
    的 `frm`（引擎实际起步的地方）。

    只有一边对不算数 —— 这也正是本用例的存在理由：**牙**在于让取件点静默退回
    "从当前位置出发"时，`node` 还是老样子、但腿的起点变了，于是这里对不上。
    """
    cfg, out = demo
    checked = 0
    for e in out.loads:
        if e.action != "attach" or e.node is None:
            continue                    # 从没有位置的载体（胎架等）上车 → 无取件点可比
        track = cfg.movers[e.carrier].track
        # 该梁在该移动体轨道上的**载运**段（带 @ 的是空驶腿），取 attach 之后的
        laden = [o for o in out.occupancy
                 if o.step is not None and "@" not in o.step
                 and o.beam_id == e.load_id and o.resource.startswith(track + ":")
                 and o.start >= e.t - 1e-9]
        assert laden, (
            f"{e.load_id}: {e.t:.3f}h 记着上了 {e.carrier}，"
            f"却没有随之而来的载运腿 —— 荷载记录与走行对不上")
        first = min(laden, key=lambda o: o.start)
        assert first.frm == e.node, (
            f"{e.load_id}: {e.t:.3f}h 荷载记的取件点是 {e.node!r}，"
            f"而 {e.carrier} 实际从 {first.frm!r} 起步 —— "
            f"取件点又是反推出来的（第 11 条那个 bug）")
        checked += 1
    assert checked > 0, "样例里没有带取件点的上车事件（用例失去意义）"


# ---------------------------------------------------------------------------
# 4. 够不着就报错 —— 不静默退回"从当前位置出发"
# ---------------------------------------------------------------------------

def _two_track_cfg() -> RunConfig:
    """荷载在 m1 的轨道上（B），却要 m2（另一条轨）去取 —— m2 够不着。"""
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="ship"),
        routes={"B32": (
            # 上 m1 的车（bind 走池派工），梁随之停在 m1 的现行位置 B
            StepDef("ride", 0.0, move={"mover": "pool", "to": "B", "bind": True}),
            # 换 m2 来取件：取件点 = 梁此刻所在（B），但 B 不在 m2 的轨道上
            StepDef("hoist", 0.0, move={"mover": "m2", "to": "Q", "from_bound": True}),
        )},
        tracks={
            "t1": TrackDef(kind="ring", positions=("A", "B"),
                           edges={"A-B": 10.0, "B-A": 10.0}),
            "t2": TrackDef(kind="path", positions=("P", "Q"), edges={"P-Q": 10.0}),
        },
        movers={
            "m1": MoverDef(track="t1", start="A", speed=1.0),
            "m2": MoverDef(track="t2", start="P", speed=1.0),
        },
        mover_pools={"pool": ("m1",)},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )


def test_off_track_pickup_raises_instead_of_silently_falling_back():
    """荷载在移动体到不了的地方 → 报错，而不是安静地"从当前位置出发"。

    静默退回正是第 11 条那个 bug 藏了几百小时的原因：不报错、不违反任何不变量、
    只在回放画面上看得见。所以这里断言**必须抛 ModelConfigError**。
    """
    with pytest.raises(ModelConfigError, match="到不了的地方"):
        SimulationEngine(_two_track_cfg()).run_replication(0)