"""统计采集与聚合：与模型内核解耦。

StatsCollector 只接收「资源键字符串 + 时间戳」回调，不持有任何 simpy / 资源对象。
因此增删工序、增删资源都不会影响监控代码。

指标定义（每条资源）：
    利用率 utilization = Σ占用(/cap·窗口W)，W = horizon 或 makespan；
    avg/max/p95_wait = 各次 request 从发出到获取的等待时长；
    queue_avg/queue_max = 时间平均队长 / 峰值队长（仅计「正在排队未获得」的请求，
    扫描线法：对 [t_request, t_acquire) 区间按事件排序求 Q(t) 的积分与峰值）。
"""
from __future__ import annotations

from collections import deque
from dataclasses import dataclass, field
from typing import Optional

__all__ = [
    "WaitRecord",
    "OccRecord",
    "StepRecord",
    "LoadEvent",
    "MoverPosEvent",
    "StatsCollector",
    "ResourceStats",
    "resource_stats",
    "OverCapacityError",
]


class OverCapacityError(RuntimeError):
    """不变量违规：某资源并发占用峰值超过容量。"""


@dataclass
class WaitRecord:
    resource: str
    beam_id: str
    step: Optional[str]
    t_request: float
    t_acquire: Optional[float] = None
    # 多候选位里没被选中的那条队：engine 当场撤销，**不是被服务**。
    # trace 要发 `wait_cancelled`，否则回放会把这条候选永远当成"还在等"。
    # 统计上看作没等到（`t_acquire is None`），不计入等待时长。
    t_cancel: Optional[float] = None
    # 空驶腿（轨道段的等待也一样）：**凡是带腿名的记录都得说清空不空** ——
    # 否则同一条腿上，占用事件说 `dh:true`、等待事件什么都不说，
    # 消费端按"缺省=载运"读就自相矛盾。见 OccRecord.dh。
    dh: bool = False


@dataclass
class OccRecord:
    resource: str
    beam_id: str
    start: float
    end: Optional[float] = None
    # 下面三个**只有"轨道段"占用**才有值：把"这条行程属于哪条腿、朝哪个方向走"
    # 直接记下来，回放端就不必再从事件流反推。
    # 原来回放靠"这段行程起点时刻、那片梁处在哪个工序区间"**猜**腿名（段键与方向无关，
    # 还要靠"这一段起点==上一段终点"**还原**走向），猜错就会把空车画成载着梁 ——
    # 见 godot/TODO.md 第 12 条。
    step: Optional[str] = None   # 腿名（**裸步名**，如 "to_truck"）
    frm: Optional[str] = None    # 段起点节点（移动体实际走行方向）
    to: Optional[str] = None     # 段终点节点
    # 空驶腿：车上没载东西（车去取件那一段）。**是字段，不是腿名后缀** ——
    # 在此之前这个物理事实被编码进腿名字符串（`to_truck@空驶`），回放再
    # `contains("@")` 解析回来，于是同一个事实被反推三遍（godot/TODO.md 第 13 条）。
    dh: bool = False
    # 这一段是**哪台移动体**走的。引擎在腿循环里本来就知道（`mv_name`），直接给出来。
    # 从前回放靠"这片梁此刻占着哪台移动体"**反推** —— 那个反推默认"一片梁同时只占一台
    # 移动体"，在 `bind`（台车绑给本梁、长期占着）**加上**龙门吊吊运（临时再占一台）之后
    # 就不成立了：龙门吊一释放，反推表里那条记录被抹掉，紧接着台车开去养护棚的段就
    # **整段丢失**（回放里台车瞬移）。同一个事实又一次被反推了三遍，第 13 条的续集。
    mover: Optional[str] = None  # 走这一段的移动体名


@dataclass
class StepRecord:
    beam_id: str
    step: str
    start: float  # 含等待的请求时刻
    end: float    # 本步执行完毕时刻
    dh: bool = False   # 空驶腿（move 步里"去取件点"那一段）；见 OccRecord.dh


@dataclass
class LoadEvent:
    """荷载的三种时刻：「谁在什么时候上了谁的车、从哪儿下来、又停在哪个节点上」。

    这是引擎里那份 `Load` 实体的**产出**，不是它的副本 —— 边界上只传 id 与字符串，
    实体的权威状态在 `model._loads`。所以回放不必再从"腿名带不带 `@空驶`"
    反推车上有没有东西、也不必从**资源账本**反推"梁停在哪个节点"
    （见 godot/TODO.md 第 13 条）。
    """

    t: float
    load_id: str
    # "attach"（吊起/上车）| "detach"（放下/下车）| "placed"（停在某节点，如 `StepDef.at`）
    # | "created"（产出物被创建）| "consumed"（产出物并入下一阶段）
    action: str
    carrier: Optional[str] = None   # attach 专用：上了谁（移动体名）
    node: Optional[str] = None      # attach = 取件点；detach = 落点；placed = 所在节点
    kind: str = ""                  # 荷载种类（beam / 将来 cage、inner_form）


@dataclass
class MoverPosEvent:
    """移动体在某一刻的**权威位置**（`_mover_pos` 的产出）。

    只给"没有轨道段可走"的位移用：line_buffer 的空台座调度、ahead 逐格前进、
    卸梁后进返回缓冲、跨线重定位。这些动作在引擎里是 0h 的，不占轨道段；
    不发事件的话，回放只能看着台座停在上一段终点（xx 项目实测"台座不动"）。

    **它不是运动描述**：回放端优先级是"仍在某条段内 → 用段插值；否则 → 用最近的
    mover_pos"。以后空台座改成真实走行时，段事件自然接管，这里可以继续发或停发，
    消费端不用改。

    `track` = 移动体此刻**生效**的轨道。line_buffer 会把台座从返回缓冲调到别的线，
    meta.movers.track 是静态 home track，不能拿它画跨线行程。
    """

    t: float
    mover: str
    node: str
    track: str = ""
    reason: str = ""   # 只给调试看：ahead / buffer / claim / relocate / empty_gantry
    # 返回缓冲里的**连续位置**（可选）：buffer = parking_<zone>，offset_m 从
    # 返回轨的入场端算起（米）。有这两个字段时，回放不再把台座画在线尾节点，
    # 而是沿返回轨排开 —— 否则多台 buffered 台座会叠成一份。
    buffer: str = ""
    offset_m: float = -1.0
    # 台车沿轨长度（米）。`offset_m` 是**车头**（区间起点）；回放要把它换算成
    # 车心（offset + length_m/2）才能首尾相接、不探出轨道。非缓冲快照为 0。
    length_m: float = 0.0


@dataclass(frozen=True)
class ResourceStats:
    resource: str
    cap: int
    utilization: float
    job_count: int
    total_busy: float
    avg_wait: float
    max_wait: float
    p95_wait: float
    queue_avg: float
    queue_max: float
    peak_concurrent: int  # 并发占用峰值（扫描线最大同刻占用）


class StatsCollector:
    """模型引擎的回调接收方。所有方法都是幂等追加、无 simpy 依赖。"""

    def __init__(self, record_steps: bool = True):
        self.record_steps = record_steps
        self.waits: list[WaitRecord] = []
        self.occ: list[OccRecord] = []
        self.steps: list[StepRecord] = []
        self.load_events: list[LoadEvent] = []
        self.mover_positions: list[MoverPosEvent] = []
        self.beam_done: dict[str, tuple[float, float]] = {}  # beam_id -> (produce, ship)
        # 逐 (resource, beam_id) 的尚未闭环记录（同梁对同资源是严格顺序处理的，用 FIFO）
        self._open_waits: dict[tuple[str, str], deque[WaitRecord]] = {}
        self._open_occ: dict[tuple[str, str], deque[OccRecord]] = {}

    # ------------------------------------------------------------------
    def on_wait_start(self, resource: str, beam_id: str, step: str, t_request: float,
                      dh: bool = False) -> None:
        rec = WaitRecord(resource, beam_id, step, t_request, dh=dh)
        self.waits.append(rec)
        self._open_waits.setdefault((resource, beam_id), deque()).append(rec)

    def on_wait_served(self, resource: str, beam_id: str, t_served: float) -> None:
        """排队结束（拿到了名额），但**先不开占用区间** —— 占用等"真的搬到位 / 梁真的上了车"再报。

        为什么要拆开：`on_acquire` 现在一个回调干两件事（①结束等待统计 ②开始占用统计），
        而**利用率正是从占用区间算的**（`resource_stats`）。像"先占存梁位再搬梁"这种，
        互斥必须提早拿（否则要么抢、要么死锁），但那时梁还没到位 ——
        如果照旧在拿到名额时就报占用，排队那 103 小时会被算成"台座被占用"。
        """
        wq = self._open_waits.get((resource, beam_id))
        if wq:
            wq.popleft().t_acquire = t_served

    def on_wait_cancel(self, resource: str, beam_id: str, t_cancel: float) -> None:
        """排队被**撤销**（多候选位里没被选中的那些）：不是拿到名额，也不是没等到。

        必须和 `on_wait_served` 分开：trace 里两者的语义不一样 ——
        前者让回放把候选从等待集合里拿掉，后者表示这一步已经可以开工。
        """
        wq = self._open_waits.get((resource, beam_id))
        if wq:
            wq.popleft().t_cancel = t_cancel

    def on_acquire(self, resource: str, beam_id: str, t_acquire: float,
                   step: Optional[str] = None,
                   frm: Optional[str] = None,
                   to: Optional[str] = None,
                   dh: bool = False,
                   mover: Optional[str] = None) -> None:
        """开启占用区间。`step`/`frm`/`to`/`dh`/`mover` 只有轨道段占用才传
        （腿名、实际走行方向、是不是空驶腿、哪台车在走）。"""
        wq = self._open_waits.get((resource, beam_id))
        if wq:   # 没排过队（或已经 on_wait_served 结掉了）就安静跳过
            wq.popleft().t_acquire = t_acquire
        # 开启占用区间
        occ = OccRecord(resource, beam_id, t_acquire, step=step, frm=frm, to=to, dh=dh,
                        mover=mover)
        self.occ.append(occ)
        self._open_occ.setdefault((resource, beam_id), deque()).append(occ)

    def on_release(self, resource: str, beam_id: str, t_release: float) -> None:
        oq = self._open_occ.get((resource, beam_id))
        if oq:
            oq.popleft().end = t_release

    # ------------------------------------------------------------------
    # 荷载：挂 / 脱
    # ------------------------------------------------------------------
    # 三个回调对应引擎里写 `Load` 的三处（`_attach` / `_detach` / `_mark_load_at`）。
    # 采集器不校验配对（它一律幂等追加、不做判断），配对由 tests/test_load.py 断言。
    # 注意**只有 attach/detach 成对交替** —— `placed` 是"停在节点上"这个另一种事实，
    # 不参与那套交替（`at` 是覆盖式写，两次 placed 之间可以没有 attach）。
    def on_load_attached(self, load_id: str, kind: str, carrier: str,
                         node: Optional[str], t: float) -> None:
        """荷载上了载体（吊起 / 上车）。`node` = 取件点（从哪儿起的）。"""
        self.load_events.append(
            LoadEvent(t=t, load_id=load_id, action="attach",
                      carrier=carrier, node=node, kind=kind))

    def on_load_detached(self, load_id: str, kind: str, node: str,
                         t: float) -> None:
        """荷载离开载体（放下 / 下车）。`node` = 落点（放到哪儿了）。"""
        self.load_events.append(
            LoadEvent(t=t, load_id=load_id, action="detach",
                      carrier=None, node=node, kind=kind))

    def on_load_placed(self, load_id: str, kind: str, node: str, t: float) -> None:
        """荷载**停在**某个节点上（工序的陈述，如 `StepDef.at` 的"骨架在胎架上"）。

        与 `on_load_detached` 同形（都带落点、都没有 carrier），区别只在动作：
        detach 是"从车上下来"，placed 是"本来就在这儿（或凭空出现在这儿）"。
        回放读它来回答"这片梁此刻在哪个节点"，不必再从资源账本反推。
        """
        self.load_events.append(
            LoadEvent(t=t, load_id=load_id, action="placed",
                      carrier=None, node=node, kind=kind))

    def on_load_created(self, load_id: str, kind: str, t: float) -> None:
        """产出物 Load 被创建（多产出物：骨架在绑扎步产出）。"""
        self.load_events.append(
            LoadEvent(t=t, load_id=load_id, action="created",
                      carrier=None, node=None, kind=kind))

    def on_load_consumed(self, load_id: str, kind: str, t: float) -> None:
        """产出物 Load 被消耗（并入梁体/下一阶段）。"""
        self.load_events.append(
            LoadEvent(t=t, load_id=load_id, action="consumed",
                      carrier=None, node=None, kind=kind))

    def on_mover_pos(self, mover: str, node: str, t: float,
                     track: str = "", reason: str = "",
                     buffer: str = "", offset_m: float = -1.0,
                     length_m: float = 0.0) -> None:
        """移动体的瞬时位置快照（0h 位移专用）。见 `MoverPosEvent`。"""
        self.mover_positions.append(
            MoverPosEvent(t=t, mover=mover, node=node, track=track, reason=reason,
                          buffer=buffer, offset_m=offset_m, length_m=length_m))

    def on_step(self, beam_id: str, step: str, t_start: float, t_end: float,
                dh: bool = False) -> None:
        if self.record_steps:
            self.steps.append(StepRecord(beam_id, step, t_start, t_end, dh=dh))

    def on_beam_done(self, beam_id: str, produce_time: float, ship_time: float) -> None:
        self.beam_done[beam_id] = (produce_time, ship_time)


# --------------------------------------------------------------------------
# 聚合
# --------------------------------------------------------------------------

def _median(values: list[float]) -> float:
    n = len(values)
    if n == 0:
        return float("nan")
    vs = sorted(values)
    if n % 2 == 1:
        return vs[n // 2]
    return (vs[n // 2 - 1] + vs[n // 2]) / 2.0


def _p95(values: list[float]) -> float:
    vs = sorted(values)
    n = len(vs)
    if n == 0:
        return float("nan")
    idx = max(0, min(n - 1, int(0.95 * n)))
    return vs[idx]


def resource_stats(
    collector: StatsCollector,
    capacities: dict[str, int],
    horizon: float,
) -> dict[str, ResourceStats]:
    """按资源聚合指标；同时做不变量断言 C2：并发占用峰值（无重叠归并）≤ 容量。"""
    out: dict[str, ResourceStats] = {}
    W = max(horizon, 1.0)

    def _end_eff(o) -> float:
        # 未闭合的占用区间（仿真结束时仍被持有，如存梁/架上）按延伸到窗口末 W 计算
        return o.end if o.end is not None else W

    for res, cap in capacities.items():
        # --- 占用区间（含开区间：end=None 按延伸到 W） ---
        occs = [o for o in collector.occ if o.resource == res and o.start < W]
        busy = sum(_end_eff(o) - o.start for o in occs)

        # 扫描线求并发占用峰值，并断言 ≤ 容量
        events: list[tuple[float, int]] = []
        for o in occs:
            events.append((o.start, +1))
            events.append((_end_eff(o), -1))
        events.sort()
        con = max_con = 0
        last = 0.0
        for t, d in events:
            con += d
            max_con = max(max_con, con)
            last = t
        if max_con > cap:
            raise OverCapacityError(
                f"资源 {res}: 并发占用峰值 {max_con} > 容量 {cap} （模型不变量被破坏）")
        util = min(1.0, busy / (cap * W)) if cap > 0 else 0.0

        # --- 等待 ---
        ws = [w for w in collector.waits
              if w.resource == res and w.t_acquire is not None]
        wait_durs = [w.t_acquire - w.t_request for w in ws]
        avg_wait = _median(wait_durs) if wait_durs else 0.0
        max_wait = max(wait_durs) if wait_durs else 0.0
        p95 = _p95(wait_durs) if wait_durs else 0.0

        # --- 队长（扫描线 Q(t) = 等待中的请求数） ---
        ev: list[tuple[float, int]] = []
        for w in ws:
            ev.append((w.t_request, +1))
            ev.append((w.t_acquire, -1))
        ev.sort()
        q = area = 0
        max_q = 0
        last_t = 0.0
        for t, d in ev:
            area += q * (t - last_t)
            q += d
            max_q = max(max_q, q)
            last_t = t
        q_avg = area / W

        out[res] = ResourceStats(
            resource=res,
            cap=cap,
            utilization=util,  # 保留全精度，展示层自行格式化
            job_count=len(occs),
            total_busy=round(busy, 2),
            avg_wait=round(avg_wait, 2),
            max_wait=round(max_wait, 2),
            p95_wait=round(p95, 2),
            queue_avg=round(q_avg, 3),
            queue_max=max_q,
            peak_concurrent=max_con,
        )
    return out