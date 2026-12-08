"""荷载（被搬运的实体）的不变量 —— godot/TODO.md 第 13 条。

第 13 条之前，"被搬的是什么、此刻在哪"**不是数据**：
  · 位置靠 `model._beam_location()` 扫 `held`/`bound` **现算**出来；
  · "车上有没有载着东西"被编码进**腿名字符串**（带不带 `@空驶`），回放再解析一遍。
同一个物理事实被反推三遍 —— 第 11 条那个 bug（回放里装车没有吊运动作）就死在这条缝里：
引擎的记账没错，错的是"从记账反推取件点"的规则，而回放侧又是另一套反推。

现在引擎里有一份显式的 `Load`，写入口有三处：`_attach` / `_detach`（真实搬运的结果）
与 `_mark_load_at`（工序的陈述，`StepDef.at`）。本文件锁住：

1. **attach/detach 严格交替、名字都是真的**：attach 一定指名一台已定义的移动体、
   detach 一定给落点，两者交替出现（不会连着上两次车）。
   `placed` 是**另一种**事件（"停在哪个节点"），不参与这套交替 —— 所以先按 action
   过滤出 attach/detach 子序列再断；
2. **投影**：`Load` 是占用账本的**投影**、不是第二本账 ——
   记着 carrier=M，那一刻就必须真的占着 M。
   两本账一旦各说各话，回放就会画出引擎没发生过的事（第 11 条）；
3. **取件点不再反推**：荷载在移动体够不着的地方时**直接报错**，
   不静默退回"从当前位置出发" —— 静默做错事正是这个 bug 藏了几百小时的原因；
4. **位置不再反推（v5）**：`placed` 事件把"荷载停在哪个节点"直接报出来，
   回放不必从资源账本反推"梁在哪儿"。而 `at` 写的是**开工**时刻的位置 ——
   排队等胎架的梁还没开工，它的骨架不可能已经在那张胎架上（容量 1）。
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

    **只对 attach/detach 断交替**：`placed`（"停在哪个节点"）是另一种事实，
    它由 `_mark_load_at` **覆盖式**写出（`at` 两次设之间可以没有 attach），
    压根不在"谁载着它"这条不变量的适用范围里。所以先按 action 过滤出子序列再断 ——
    仍然读**原始**事件列表（不是引擎另给的什么投影），牙还在。
    """
    cfg, out = demo
    nodes = {str(p) for td in cfg.tracks.values() for p in td.positions}
    movers = set(cfg.movers)

    per = _by_load(out)
    assert per, "样例里一个荷载事件都没有（用例失去意义）"

    checked = 0
    for load_id, evs in per.items():
        seq = [e for e in evs if e.action in ("attach", "detach")]
        assert seq[0].action == "attach", f"{load_id}: 第一件事应该是上车，不是下车"
        assert seq[-1].action == "detach", f"{load_id}: 最后应该落了地（装车）"
        for i, e in enumerate(seq):
            if i:
                assert seq[i - 1].action != e.action, (
                    f"{load_id}: {e.t:.3f}h 连着两次 {e.action} —— "
                    f"换载体必须先脱旧车，否则消费侧又得自己推")
            if e.action == "attach":
                assert e.carrier in movers, (
                    f"{load_id}: {e.t:.3f}h 上的是 {e.carrier!r}，不是已定义的移动体")
                assert e.carrier is not None
            else:
                assert e.carrier is None, f"{load_id}: detach 不该带 carrier"
                assert e.node is not None, f"{load_id}: detach 必须给落点"
            checked += 1
        for e in evs:
            if e.action == "placed":
                assert e.carrier is None, f"{load_id}: placed 不该带 carrier（它没在车上）"
                assert e.node is not None, f"{load_id}: placed 必须给节点"
            if e.node is not None:
                assert e.node in nodes, (
                    f"{load_id}: {e.t:.3f}h 的 {e.node!r} 不是任何轨道上的节点")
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
        # 该梁在该移动体轨道上的**载运**段（dh=True 的是空驶腿），取 attach 之后的
        laden = [o for o in out.occupancy
                 if o.step is not None and not o.dh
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
    """荷载停在 t1 的节点 A 上，却要 t2 上的 m2 去取 —— m2 够不着。"""
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="ship"),
        routes={"B32": (
            # 骨架在 A 等着（t1 的节点）
            StepDef("bind", 1.0, at="A"),
            # 换 m2 来取件：取件点 = 荷载此刻所在（A），但 A 不在 m2 的轨道上
            StepDef("hoist", 0.0, move={"mover": "m2", "to": "Q", "from_bound": True}),
        )},
        tracks={
            "t1": TrackDef(kind="ring", positions=("A", "B"),
                           edges={"A-B": 10.0, "B-A": 10.0}),
            "t2": TrackDef(kind="path", positions=("P", "Q"), edges={"P-Q": 10.0}),
        },
        movers={"m2": MoverDef(track="t2", start="P", speed=1.0)},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )


def test_off_track_pickup_raises_instead_of_silently_falling_back():
    """荷载在移动体到不了的地方 → 报错，而不是安静地"从当前位置出发"。

    静默退回正是第 11 条那个 bug 藏了几百小时的原因：不报错、不违反任何不变量、
    只在回放画面上看得见。所以这里断言**必须抛 ModelConfigError**。
    """
    with pytest.raises(ModelConfigError, match="到不了的地方"):
        SimulationEngine(_two_track_cfg()).run_replication(0)


# ---------------------------------------------------------------------------
# 5. `StepDef.at`：工序步声明"荷载此刻停在这个节点上"
# ---------------------------------------------------------------------------
#
# 在 `at` 之前，`Load` 的位置**只在 move 步里写**（`_attach`/`_detach` 是仅有的两个
# 写入口）。于是"骨架此刻在胎架上"这句大白话在引擎里写不出来 —— `jig` 是个扁平容量
# 池、没有"在哪"，回放只能让骨架凭空跳到台车上（godot/TODO.md 第 1 条末尾那句
# "更真实、但还没做"）。`at` 就是给普通工序步的第一处、也是唯一一处声明式写入口。

def _at_cfg(at_value: str, nodes=("A", "B")) -> RunConfig:
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="ship"),
        routes={"B32": (
            StepDef("bind", 5.0, at=at_value),
            StepDef("hoist", 0.0, move={"mover": "g", "from_bound": True, "to": "B"}),
        )},
        tracks={"t1": TrackDef(kind="path", positions=nodes,
                               edges={"A-B": 10.0})},
        movers={"g": MoverDef(track="t1", start="B", speed=1.0)},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )


def test_at_writes_the_load_position_and_the_hoist_picks_it_up():
    """`at` 声明的节点，就是后来搬运时**真正走的那条腿**的起点。

    这里刻意从两个独立的地方取值：一边读 `Load` 落在哪儿（attach 事件的 node），
    一边读引擎实际走行的线段（occupancy 的 frm）。两边对得上，才说明 `at` 不是
    写了个没人看的字段，而是真的决定了搬运起点。
    """
    out = SimulationEngine(_at_cfg("A")).run_replication(0)
    attaches = [e for e in out.loads if e.action == "attach"]
    assert len(attaches) == 1, f"应当恰好有一次上车：{out.loads}"
    assert attaches[0].node == "A", (
        f"荷载记的取件点是 {attaches[0].node!r}，而 at 声明的是 'A'")
    laden = [o for o in out.occupancy if not o.dh and o.step == "hoist"]
    assert laden, "吊运步没有走出任何载运段"
    assert min(laden, key=lambda o: o.start).frm == "A", "吊运没从 at 声明的节点起步"


def test_at_marks_where_the_load_is_before_any_move():
    """在任何 move 步发生之前，`load_place` 就该答出 `at` 声明的那个节点。

    这是本片要补的洞：以前这段时间荷载**没有位置**，回放只能让它瞬移。
    """
    cfg = _at_cfg("A")
    eng = SimulationEngine(cfg)
    seen: list[tuple[float, object]] = []
    orig = eng._exec_move

    def spy(env, item, step, *a, **kw):
        if step.name == "hoist":
            # 生成器体在首次 next() 才跑，此时 bind 步已整步做完、吊运一步都还没走
            seen.append((env.now, eng.load_place(item.beam_id)))
        return orig(env, item, step, *a, **kw)

    eng._exec_move = spy
    eng.run_replication(0)
    assert seen, "吊运步一次都没跑到（用例失去意义）"
    t, place = seen[0]
    assert place == "A", f"吊运开始时荷载在 {place!r}，应为 at 声明的 'A'（t={t:.3f}h）"


def test_at_that_is_not_a_track_node_is_rejected_statically():
    """`at` 指向没有位置的地方 → **建引擎时就报错**，不是等龙门吊真去取件才炸。

    与 `_load_pickup` 的运行时闸门同一个口径（第 4 节那条）：荷载的位置只能落在
    轨道节点上，否则搬运它的移动体够不着。区别只在**报错早晚与病根指向**：
    静态这条说"某工序的 at 写错了"，运行那条说"取件点解析到 X、移动体够不着"
    —— 后者会把注意力引向移动体/拓扑，其实配置错在 `at`。所以断言卡在**构造**上，
    证明它确实没等到运行时。
    """
    with pytest.raises(ModelConfigError, match="不是任何轨道上的节点"):
        SimulationEngine(_at_cfg("no_such_place"))


def test_at_is_written_when_work_starts_not_when_queuing(demo):
    """`at` 报的是**开工**时刻的位置，不是排队那一刻的。

    t=0 时 8 片梁一起进 `rebar_bind`，而胎架容量是 1 —— 只有一片真开工。
    写成"步一开始就写"，8 片梁的 `Load.node` 全变成 `jigs`、而 `jig` 资源只有一片
    拿着：引擎自己两本账先打架，回放（v5 起直接读这个事实）会把 8 片梁一起画到胎架上。

    两边**各自独立**取值：一边读荷载事件（`placed` 的时刻），一边读**占用账本**
    （什么时候真拿到胎架）。只在一边打转就测不出"写早了"。
    """
    cfg, out = demo
    got_jig = {}
    for w in out.waits:
        if w.resource == "jig" and w.t_acquire is not None:
            got_jig[w.beam_id] = min(got_jig.get(w.beam_id, float("inf")), w.t_acquire)
    assert got_jig, "样例里没有胎架占用记录（用例失去意义）"

    said_jigs = {}
    for e in out.loads:
        if e.action == "placed" and e.node == "jigs":
            said_jigs[e.load_id] = min(said_jigs.get(e.load_id, float("inf")), e.t)
    assert said_jigs, "一个 placed 事件都没有（用例失去意义）"

    queued = 0
    for bid, t_got in sorted(got_jig.items()):
        if bid not in said_jigs:
            continue
        if t_got > 1e-9:
            queued += 1
        assert said_jigs[bid] >= t_got - 1e-9, (
            f"{bid}: {said_jigs[bid]:.4f}h 就说它的骨架在胎架上，"
            f"可胎架到 {t_got:.4f}h 才真拿到 —— "
            f"排队等胎架的梁还没开工，骨架不可能已经在那张胎架上")
    assert queued > 0, (
        "样例里没有任何一片梁等过胎架 —— 这条断言没牙（失去意义）："
        f"胎架占用时刻 {sorted(got_jig.values())}")


def _place_hold_cfg() -> RunConfig:
    """两片梁共用 A 这个位置：第一片绑完还停在 A，第二片不能同时进 A。

    资源（jig）和位置（A）故意不同步：`bind` 一结束就释放 jig，但骨架要等
    `wait` 之后才被龙门吊吊走。旧实现只看 jig 资源，第二片会在 t=1 就宣告
    "我在 A"，和第一片重叠；这里锁住**位置占用独立于资源占用**。
    """
    return RunConfig(
        scenario=ScenarioParams(
            replications=1, collect_detail=True, completion_event="ship",
            extra_resources={"jig": 1, "crew": 2, "hold": 2}),
        routes={"B32": (
            StepDef("bind", 1.0, acquire=("jig", "crew"), at="A"),
            StepDef("wait", 1.0, acquire=("hold",)),
            StepDef("hoist", 0.0,
                    move={"mover": "g", "from_bound": True, "to": "B"}),
        )},
        tracks={"t1": TrackDef(kind="path", positions=("A", "B"),
                               edges={"A-B": 1.0})},
        movers={"g": MoverDef(track="t1", start="B", speed=1.0)},
        demand=(
            BeamItem("B32-001", "B32", release_time=0.0),
            BeamItem("B32-002", "B32", release_time=0.0),
        ),
    )


def test_at_place_is_not_reusable_until_the_load_is_hoisted():
    """`at` 的位置要占到荷载真的被吊走，而不是占用的资源一释放就腾出来。

    两边独立取值：一边读 `placed` 事件（位置声明），一边读 `attach` 事件
    （第一片梁真的上了龙门吊）。第二片的 `placed` 不能早于第一片的 `attach`，
    否则同一张胎架上会同时有两片梁 —— 回放里就会出现"一片看得见、一片凭空消失"。
    """
    out = SimulationEngine(_place_hold_cfg()).run_replication(0)
    placed = {}
    for e in out.loads:
        if e.action == "placed" and e.node == "A":
            placed[e.load_id] = min(placed.get(e.load_id, float("inf")), e.t)
    hauled = {}
    for e in out.loads:
        if e.action == "attach":
            hauled[e.load_id] = min(hauled.get(e.load_id, float("inf")), e.t)

    assert set(placed) == {"B32-001", "B32-002"}, (
        f"两片梁都应在 A 声明过位置，实际 {placed}")
    assert "B32-001" in hauled and "B32-002" in hauled, (
        f"两片梁都该被吊走，实际 {hauled}")
    assert placed["B32-002"] >= hauled["B32-001"] - 1e-9, (
        f"第二片在 {placed['B32-002']:.3f}h 就放到 A，"
        f"可第一片到 {hauled['B32-001']:.3f}h 才被吊走 —— "
        f"同一个位置不能同时停两片梁")


@pytest.mark.parametrize("kwargs, why", [
    ({"move": {"mover": "g", "to": "B"}}, "move"),
    ({"parallel": ("a",)}, "parallel"),
    ({"wait_free": "bed"}, "wait_free"),
])
def test_at_is_mutually_exclusive(kwargs, why):
    """`at` 不能和 move/parallel/wait_free 同时给 —— 那些步的语义里没有"声明位置"这一席。

    process_time 给 0：这些步各自还有"必须是 0 时长/不能带资源"的前置校验，
    先触发的话就测不到 at 这条了。
    """
    with pytest.raises(ValueError, match=rf"at 与 {why}|at 不能与 {why}"):
        StepDef("s", 0.0, at="A", **kwargs)


# ---------------------------------------------------------------------------
# 6. L2 第一片：龙门吊把钢筋骨架从胎架吊到台车所在的模板位
# ---------------------------------------------------------------------------

def test_gantry_hoists_the_cage_from_the_jig_onto_the_pallet(demo):
    """`hoist_cage` 那一步：空驶去胎架 → 载着骨架 → 落在本线台车停的那个模板位。

    这是本片要"看得见"的那段位移 —— 在此之前骨架是**瞬间出现**在台车上的
    （`godot/TODO.md` 第 1 条末尾那句"更真实、但还没做"）。四条一起查，
    缺任何一条都说明这段位移是编出来的：

      · 空驶腿终点 = `jigs` —— 龙门吊**真的开去了胎架**，不是原地起吊；
      · 载运腿起点 = `jigs` —— 骨架是从**胎架上**被抬起来的；
      · 载运腿终点 = `pallet_to_cure` 的载运腿起点 —— 即台车停的那个本线模板位。
        两边**各自独立解出来**：hoist_cage 走 `to_bound`（问绑定的那台车在哪），
        pallet_to_cure 走显式 `from` 数组 + 本车轨道过滤。同一个事实两条路径，
        对不上就说明"送到哪"是猜的；
      · 上车那一刻荷载记的取件点 = `jigs`。
    """
    cfg, out = demo
    if not any(s.name == "hoist_cage" for r in cfg.routes.values() for s in r):
        pytest.skip("该工序链里没有龙门吊吊运骨架那一步")

    def legs(beam: str, step: str, **kw):
        return [o for o in out.occupancy
                if o.beam_id == beam and o.step == step
                and all(getattr(o, k) == v for k, v in kw.items())]

    checked = 0
    for beam in sorted({r.beam_id for r in out.steps}):
        hoist = legs(beam, "hoist_cage")
        cure = legs(beam, "pallet_to_cure", dh=False)
        if not hoist or not cure:
            continue
        checked += 1
        dh = sorted([o for o in hoist if o.dh], key=lambda o: o.start)
        ld = sorted([o for o in hoist if not o.dh], key=lambda o: o.start)
        assert dh, f"{beam}: hoist_cage 没有空驶腿 —— 龙门吊没去取骨架（骨架是瞬移的）"
        assert ld, f"{beam}: hoist_cage 没有载运腿"
        assert dh[-1].to == "jigs", (
            f"{beam}: 空驶腿开到了 {dh[-1].to!r} 而不是胎架 jigs —— 没去胎架取件")
        assert ld[0].frm == "jigs", (
            f"{beam}: 载运腿从 {ld[0].frm!r} 起步，不是从胎架 jigs 抬起来的")
        want = min(cure, key=lambda o: o.start).frm
        assert ld[-1].to == want, (
            f"{beam}: 骨架落在 {ld[-1].to!r}，而本线台车停在 {want!r} —— "
            f"送错了模板位（`to_bound` 解出来的目标与台车实际位置对不上）")

        at = [e for e in out.loads if e.load_id == beam and e.action == "attach"
              and e.carrier == "g1"]
        assert at, f"{beam}: 从未由 g1 吊起"
        assert at[0].node == "jigs", (
            f"{beam}: 记的取件点是 {at[0].node!r}，不是胎架 jigs")
    assert checked > 0, "样例里没有走到龙门吊吊运骨架那一步（用例失去意义）"


# ---------------------------------------------------------------------------
# 7. `move.to_bound`：目标位 = 本梁绑定的那台车此刻所在（运行时才知道）
# ---------------------------------------------------------------------------
#
# 吊运步就是靠它：`mover` 是龙门吊，而"该送到哪儿"取决于**绑着本梁的那台台车**
# 停在哪个模板位 —— 两个移动体不是同一个，配置里写不出那个节点名。

def _bound_pair_cfg(hoist_move: dict, with_bind: bool = True) -> RunConfig:
    """m1 在 t1 上（绑给本梁），m2 在 t2 上（假装是来吊运的龙门吊）。"""
    steps = []
    if with_bind:
        steps.append(StepDef("ride", 0.0, move={"mover": "pool", "to": "B", "bind": True}))
    steps.append(StepDef("hoist", 0.0, move=hoist_move))
    return RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="ship"),
        routes={"B32": tuple(steps)},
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


def test_to_bound_targets_the_bound_mover_not_the_step_mover():
    """`to_bound` 解出来的是**绑定的那台车**的位置，不是本步 `mover` 自己的。

    把两者搞混（写成 `self._mover_pos[pool_name]`）是这条最自然的错误 ——
    在吊运步里那会让龙门吊"送到它自己现在停的地方"，位移整段消失。
    这里特意让两台车**同轨**，就是为了让"解对了"和"解错了"都跑得通，
    只差走行段的有无 —— 报错是挡不住这个错的。
    """
    cfg = RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=True,
                                completion_event="ship"),
        routes={"B32": (
            StepDef("ride", 0.0, move={"mover": "pool", "to": "B", "bind": True}),
            StepDef("hoist", 0.0, move={"mover": "m2", "to_bound": True}),
        )},
        tracks={"t1": TrackDef(kind="path", positions=("P", "B", "Q"),
                               edges={"P-B": 10.0, "B-Q": 10.0})},
        movers={
            "m1": MoverDef(track="t1", start="P", speed=1.0),
            "m2": MoverDef(track="t1", start="P", speed=1.0),
        },
        mover_pools={"pool": ("m1",)},
        demand=(BeamItem("B32-001", "B32", release_time=0.0),),
    )
    out = SimulationEngine(cfg).run_replication(0)
    segs = [o for o in out.occupancy if o.beam_id == "B32-001" and o.step == "hoist"]
    assert segs, ("m2 一步都没走 —— to_bound 解成了它自己现在停的地方"
                  "（那是**本步 mover** 的位置，不是绑定的 m1 的）")
    assert segs[-1].to == "B", (
        f"m2 停在了 {segs[-1].to!r}，而绑定的 m1 在 'B' —— to_bound 认错了车")


def test_to_bound_off_track_raises_instead_of_silently_falling_back():
    """绑定的那台车停在移动体到不了的地方 → 报错（与取件点同一口径）。"""
    with pytest.raises(ModelConfigError, match="到不了的地方"):
        SimulationEngine(_bound_pair_cfg(
            {"mover": "m2", "from_bound": True, "to_bound": True})) \
            .run_replication(0)


def test_to_bound_without_a_bound_mover_raises():
    """没有绑定就没有「送到哪」这回事 —— 报错，不是随便挑个地方。"""
    with pytest.raises(ModelConfigError, match="已绑定一台移动体"):
        SimulationEngine(_bound_pair_cfg(
            {"mover": "m2", "to_bound": True}, with_bind=False)) \
            .run_replication(0)


@pytest.mark.parametrize("move, why", [
    ({"mover": "m1", "to": "B", "to_bound": True}, "恰好给一个"),
    ({"mover": "m1"}, "恰好给一个"),
    ({"mover": "m1", "to_bound": True, "bind": True}, "不能同时给"),
])
def test_to_bound_static_rules(move, why):
    """`to` 与 `to_bound` 恰好给一个；`to_bound` 与 `bind` 互斥（说的不是一台车）。"""
    with pytest.raises(ValueError, match=why):
        StepDef("s", 0.0, move=move)


def test_to_bound_survives_the_toml_roundtrip(tmp_path):
    """`to_bound` 必须能导出再回读（漏写字段是第 11 条那个 bug 的老病根）。"""
    cfg = _bound_pair_cfg({"mover": "m2", "from_bound": True, "to_bound": True})
    path = tmp_path / "c.toml"
    cfg.to_toml(path)
    back = RunConfig.from_toml(path)
    assert back.routes == cfg.routes
    assert back.routes["B32"][-1].move.get("to_bound") is True
    assert "to" not in back.routes["B32"][-1].move


def test_at_survives_the_toml_roundtrip(tmp_path):
    """`at` 必须能导出再回读 —— 第 11 条那个 bug 就是漏写字段导致的（见
    test_toml_roundtrip.py 的回归锚点）。这里对单个字段单独钉一次。"""
    cfg = _at_cfg("A")
    path = tmp_path / "c.toml"
    cfg.to_toml(path)
    back = RunConfig.from_toml(path)
    assert back.routes == cfg.routes
    assert back.routes["B32"][0].at == "A"