"""simpy 仿真内核。

进程拓扑（一个复现 = 一个 simpy.Environment）：
    每个 BeamItem 一个进程 _beam_flow()，沿 route 表逐 step：
        步开始 → 释放 step.release 的已持资源 → 按全局锁序请求缺失资源
               → 采样节拍 timeout → 自动释放未 hold 的新资源 → 记录 step 区间
    watchdog 超时进程兜底检测死锁 / 失控排队。

防死锁设计（硬约束）：
    1. 多资源严格按全局注册顺序（build_resource_capacities 键序）递增获取；
    2. 持有资源 ≠ 允许再请求"锁序更低"的资源 —— 更高序请求在此之前必须已释放；
    3. 该规则在引擎初始化时对全部 route 做**静态检查**，运行中 debug 再断言一次，
       违反直接抛 ModelConfigError / AssertionError，不会静默死锁。
"""
from __future__ import annotations

import dataclasses
import random
from dataclasses import dataclass, field
from typing import Optional

import simpy

from .config import RunConfig, ScenarioParams, _worst_of, sample_duration
from .data import BeamItem, validate_demand
from .monitor import (LoadEvent, MoverPosEvent, OccRecord, ResourceStats,
                      StatsCollector, WaitRecord, resource_stats)
from .policy import make_policy

__all__ = [
    "ModelConfigError",
    "ModelTimeoutError",
    "ReliableResource",
    "ReliablePriorityResource",
    "SimulationEngine",
    "ReplicationOutput",
    "Load",
    "Leg",
    "LOAD_KIND_BEAM",
    "LEG_DEADHEAD",
    "LEG_LADEN",
]

# edd 派工下故障请求的优先级：比任何梁的 (urg, seq) 都靠后 → 故障只在
# 现场空闲或已无梁等待时受理，永不抢梁的槽。类型与梁请求保持同构 (float, int)。
_FAIL_PRIORITY = (float("inf"), 10**9)

# 线上槽位合并容差（米）：相邻节点之间的轨道边长 <= 它，就视为**同一个物理位置**。
# 生成器给“模板/养护与移动台座同位”的边写 0.01m；xx 的 L03 `cure3` 与
# `pallet8` 是 0.5m。测试夹具用 1.0m 的边，不会被误并。
_SLOT_MERGE_TOL_M = 0.6


def _edge_len_m(td, a: str, b: str) -> float:
    """轨道上 a→b 的边长（米）；没有这条边返回 +inf（当作不相邻/不合并）。"""
    ed = getattr(td, "edges", {}) or {}
    if f"{a}-{b}" in ed:
        return float(ed[f"{a}-{b}"])
    if f"{b}-{a}" in ed:
        return float(ed[f"{b}-{a}"])
    return float("inf")


class ModelConfigError(ValueError):
    """配置/工序链定义错误（在运行前被静态检查捕获）。"""


class ModelTimeoutError(RuntimeError):
    """watchdog 触发：疑似死锁或队列无穷增长。"""


class _ReliableMixin:
    """可故障资源的公共逻辑（mixin，经 MRO 落到 simpy.Resource / PriorityResource）。

    故障请求的优先级由 fail_priority 控制：
      - None（默认，fcfs 分支）：用裸 request()，与旧 ReliableResource 逐位一致；
      - 非 None（edd 分支）：请求带该优先级。类型必须与梁的请求同构
        （全链路统一 (float, int) tuple），否则 SortedQueue.sort 会抛 TypeError。
    进行中的作业不被打断（相比真实停机偏乐观，量级小时级可接受；
    需要精确可改用 simpy.PreemptiveResource）。
    """

    def __init__(self, env, capacity, mtbf: float, mttr: float, rng: random.Random,
                 fail_priority=None):
        super().__init__(env, capacity)
        self._rng = rng
        self._mtbf = mtbf
        self._mttr = mttr
        self._fail_priority = fail_priority
        self._fail_proc = env.process(self._failure_loop())

    def _failure_loop(self):
        while True:
            yield self._env.timeout(self._rng.expovariate(1.0 / self._mtbf))
            job = (self.request(priority=self._fail_priority)
                   if self._fail_priority is not None else self.request())
            yield job  # 等一台"占用"空出来等效于等故障被受理
            yield self._env.timeout(self._rng.expovariate(1.0 / self._mttr))
            self.release(job)


class ReliableResource(_ReliableMixin, simpy.Resource):
    """非抢占式故障资源（先到先得派工）。"""


class ReliablePriorityResource(_ReliableMixin, simpy.PriorityResource):
    """非抢占式故障资源 + 按优先级派工（dispatch='edd' 时使用）。"""


# --------------------------------------------------------------------------
# 荷载：搬运作业里「被搬的东西」
# --------------------------------------------------------------------------
# 种类：第 1 步只有"梁"这一类。种类表（`LoadKindDef` + modes 能力声明）与载体能力
# （`MoverDef.mode`/`retains`）留到第 3 步一起做 —— 见 godot/TODO.md 第 13.6。
LOAD_KIND_BEAM = "beam"

# 搬运作业里的两种腿：空驶（车去取件，车上没东西）| 载运（带着荷载走）
LEG_DEADHEAD = "deadhead"
LEG_LADEN = "laden"


@dataclass(frozen=True)
class Leg:
    """搬运作业里的一条腿。

    "空不空"是 `kind` 这个**字段**，不是腿名的一部分 —— `kind` 直接变成 trace 里的
    `dh` 字段。第 2 步之前它被编码进腿名字符串（`to_truck@空驶`），回放再
    `contains("@")` 解析回来：一个物理事实编码进显示格式，于是三处各自反推
    （godot/TODO.md 第 13 条）。
    """

    to: str
    kind: str                       # LEG_DEADHEAD | LEG_LADEN
    load: Optional[str] = None      # 这条腿上载的是谁（空驶腿恒为 None）


@dataclass
class Load:
    """搬运作业里的「被搬的东西」—— 引擎里第一份非字符串键的显式状态。

    （另一份是"载体在哪"：`_mover_pos`。在这之前，"荷载在哪"根本没有状态，
    每次要用时靠 `_beam_location()` 扫 `held`/`bound` 现算 —— 现算的规则和 SimPy
    那本账各自演化、没人负责对齐，godot/TODO.md 第 11 条那个 bug 就死在这条缝里。）

    **形状上是纯数据**（一个方法都没有）—— 实体性不在方法里，在**被谁写、活多久、
    边界上怎么传**：

      · 写入口只有 `_attach` / `_detach` / `_mark_load_at` 三处（多一处就漂）——
        前两处写"被搬动的结果"，第三处写"工序声明的待着"（`StepDef.at`）；
      · 位置只存一份：在载体上时 `node` 恒为 None，`_mark_load_at` 在载体上时
        要么什么都不做、要么报错，绝不会两处同时有值；
      · 从开工到交付是同一个，**不许重建**；
      · 边界上**只传 id**（`LoadEvent`、trace 事件里都是字符串），不传对象。

    所以别把它当 DTO 用：想写 `deepcopy(load)`、或构造一份"当前状态"来用，
    那就是回到 `_beam_location()` 的老路上了。

    **位置只存一份**：在载体上时 `node` 存 None，位置统一读载体（`load_place`）。
    两边都存迟早会漂开 —— 这正是"载体一开走、荷载位置就过期"的来源。

    注意它只覆盖**有位置的载体**（轨道移动体 + 轨道上的节点）。`jig`/`bed` 这类
    只有数量、没有"在哪"的容量池本身不在内；但只要工序用 `StepDef.at` 声明的
    节点（如 `jigs3`），`node` 就有值，并由 **`_place_owner` 独立占用**到荷载真的
    被吊走 —— 胎架资源提前释放不会把位置一起释放。
    """

    id: str
    kind: str = LOAD_KIND_BEAM
    node: Optional[str] = None      # 不在载体上时：在哪个节点
    carrier: Optional[str] = None   # 被谁载着（移动体名）；None = 没在载体上
    since: float = 0.0              # 进当前状态的时刻


@dataclass(frozen=True)
class ReplicationOutput:
    """单次复现的结果。"""

    rep_index: int
    makespan_h: float
    beam_times: tuple[tuple[str, float, float], ...]  # (beam_id, produce_time, ship_time)，按需求顺序
    resource_stats: dict[str, ResourceStats]          # 聚合后的资源指标
    steps: tuple["object", ...]                        # StepRecord 明细（甘特图；detail=False 为空）
    occupancy: tuple[OccRecord, ...] = ()             # 全部资源占用区间（动画下半区用）
    waits: tuple[WaitRecord, ...] = ()                # 全部等待区间（排队数/等待时间用）
    mover_stats: dict[str, tuple[int, float, float]] = field(default_factory=dict)
    # 移动体走行统计：{mover: (趟数, 累计米, 累计小时)}，趟数=空了/载运各算一次有边走行的"腿"
    loads: tuple[LoadEvent, ...] = ()                  # LoadEvent 明细（荷载挂/脱时刻）
    # 移动体的瞬时位置（0h 位移专用；见 monitor.MoverPosEvent）。
    # 有段事件的地方不用它；没有段可走的位移（空台座调度/回缓冲/跨线）靠它。
    mover_positions: tuple[MoverPosEvent, ...] = ()
    # 注意这里**只出事件、不出状态快照** —— 引擎的`_loads` 才是权威。
    # 再出一份"终态"就是复印件，两份迟早对不上（godot/TODO.md 第 13.4）。


class SimulationEngine:
    def __init__(self, cfg: RunConfig, rng: Optional[random.Random] = None):
        # 先做参数成对校验，再按场景架梁节奏给未指定 install_h 的梁补值（幂等）
        if (cfg.scenario.install_start is None) != (cfg.scenario.install_per_day is None):
            raise ModelConfigError("install_start 与 install_per_day 必须同时给出（或都不给）")
        self.cfg = cfg
        if cfg.scenario.install_start is not None:
            from .data import attach_install_plan
            demand = attach_install_plan(
                cfg.demand, cfg.scenario.install_start, cfg.scenario.install_per_day)
            self.cfg = dataclasses.replace(cfg, demand=demand)
        self.rng = rng if rng is not None else random.Random(self.cfg.scenario.seed)
        # 移动体初始位置与走行统计（run_replication 每复现会重新重置）
        self._mover_pos = {m: mv.start for m, mv in self.cfg.movers.items()}
        # 运行时轨道：同规格台座可以被派到别的线（空台座由龙门吊 0h 搬到目标线），
        # 所以"这台车现在在哪条轨"必须可与配置里的 home track 不同。
        self._mover_track = {m: mv.track for m, mv in self.cfg.movers.items()}
        self._mover_stats = {}
        # 荷载表：引擎里唯一一份"被搬的东西"的状态（每复现重建，见 run_replication）
        self._loads: dict[str, Load] = {}
        # `StepDef.at` 声明的**位置占用**：node -> load_id。
        # 与资源占用分开记：胎架资源在绑扎完就释放，骨架却还停在胎架上等龙门吊；
        # 资源账本说"空出来了"不等于位置空出来了。位置只在荷载真的离开时释放
        # （`_attach` 上车，或 `at` 改到另一个节点）。
        self._place_owner: dict[str, str] = {}
        self._place_waiters: dict[str, list] = {}
        # 末端 ahead 台座催进缓冲的去重集合（测试会直接调 claim，不经过 run_replication）
        self._tail_advancing: set[str] = set()
        # 台座停车区：{台座: 停车区资源键}；空 = 旧模型（不建模停车）
        self._pallet_parking: dict[str, str] = {}
        # 线上循环模型（pallet_return_mode = "line_buffer"）的静态计划。
        # 在 `_validate` 里按布局算出来；`run_replication` 只负责绑 env/建缓冲。
        # 这些字段在旧模型下保持为空，不参与任何分支。
        self._line_buffer_mode = str(cfg.scenario.pallet_return_mode) == "line_buffer"
        self._station_line: dict[str, str] = {}
        self._line_track: dict[str, str] = {}
        self._line_start_node: dict[str, str] = {}
        self._line_end_node: dict[str, str] = {}
        self._line_slots: dict[str, list[str]] = {}
        # 槽位是**物理位置**，不是节点名：同一个位置可能有多个别名
        # （`cure` 与 `pallet14` 都是 60m）。`_line_slot_aliases[lid]` 是
        # 每个槽位的节点集合；`_line_node_slot[lid]` 是节点 → 槽位下标。
        self._line_slot_aliases: dict[str, list[list[str]]] = {}
        self._line_node_slot: dict[str, dict[str, int]] = {}
        self._line_local_pallets: dict[str, list[str]] = {}
        self._start_pallet_plan: dict[str, str] = {}
        self._pallet_line: dict[str, str] = {}
        self._pallet_initial_state: dict[str, str] = {}
        # 运行时槽位预留：载梁台座在走行期间先把整段路径占住，
        # 免得空台座被推到它要去的格位上（每复现重建）。
        self._slot_reserved: dict[tuple[str, int], str] = {}
        # 产线剩余待产梁数 / 是否已进入“线头优先排空台座”阶段。
        # 只有 beam_types 能把需求映射到产线时才启用；老配置保持旧行为。
        self._line_remaining: dict[str, int] = {}
        self._line_staging: dict[str, bool] = {}
        # 缓冲连续位置（每复现重建；构造期先建空表，便于直接调用内部方法的单测）
        self._pallet_buffer_intervals: dict[str, list[dict]] = {}
        self._pallet_offset: dict[str, dict] = {}
        self._validate()
        # 排队策略只在这里选一次；FCFS 是默认，EDD 保留既有行为。
        self._policy = make_policy(cfg.scenario.dispatch)

    # ------------------------------------------------------------------
    # 初始化校验
    # ------------------------------------------------------------------
    def _validate(self) -> None:
        s: ScenarioParams = self.cfg.scenario
        validate_demand(self.cfg.demand, self.cfg.routes)
        # 多梁型/多产线/多工区的归属：越界照样能跑、exit 0、数字全错，必须硬拒。
        from .ownership import OwnershipError, validate_ownership
        try:
            validate_ownership(self.cfg)
        except OwnershipError as e:
            raise ModelConfigError(str(e)) from e
        if (s.install_start is None) != (s.install_per_day is None):
            raise ModelConfigError(
                "install_start 与 install_per_day 必须同时给出（或都不给）")
        self._caps_base = s.build_resource_capacities()  # 普通资源（route 检查/锁序基准）
        self._caps = self.cfg.full_capacity_registry()   # 全量：普通 + 移动体 + 轨道段
        self._idx = {k: i for i, k in enumerate(self._caps)}  # 全局锁序
        if s.dispatch not in ("fcfs", "edd"):
            raise ModelConfigError(f"dispatch={s.dispatch!r}，应为 'fcfs'|'edd'")
        if s.pallet_return_mode not in ("", "gantry_parking", "line_buffer"):
            raise ModelConfigError(
                f"pallet_return_mode={s.pallet_return_mode!r}，"
                f"应为 ''|'gantry_parking'|'line_buffer'")
        self._seq = {it.beam_id: i for i, it in enumerate(self.cfg.demand)}  # 需求序，打破平局
        self._validate_load_marks()
        self._validate_moves()
        self._validate_parking()
        self._validate_line_buffer()

        if s.completion_event not in ("storage", "ship"):
            raise ModelConfigError(f"completion_event={s.completion_event!r}，应为 storage|ship")

        caps = self._caps_base

        for typ, route in self.cfg.routes.items():
            for step in route:
                for k in (step.acquire + step.hold + step.release + step.hand_off):
                    if k not in caps:
                        raise ModelConfigError(
                            f"route[{typ}].{step.name} 引用了未注册资源 {k!r}，"
                            f"可用：{sorted(caps)}"
                        )
                # hand_off_bound 允许池名（池不在 scenario 资源表里，但在全量注册表里）。
                for k in step.hand_off_bound:
                    if k not in self._caps:
                        raise ModelConfigError(
                            f"route[{typ}].{step.name}: hand_off_bound 引用了未注册资源 "
                            f"{k!r}，可用：{sorted(self._caps)}")
                if any(caps[k] < 1 for k in step.acquire + step.hold + step.hand_off
                       if k in caps):
                    bad = [k for k in step.acquire + step.hold + step.hand_off
                           if k in caps and caps[k] < 1]
                    raise ModelConfigError(
                        f"route[{typ}].{step.name} 所需资源容量为 0：{bad}")
                if any(self._caps[k] < 1 for k in step.hand_off_bound
                       if k in self._caps):
                    bad = [k for k in step.hand_off_bound
                           if k in self._caps and self._caps[k] < 1]
                    raise ModelConfigError(
                        f"route[{typ}].{step.name} hand_off_bound 容量为 0：{bad}")
            self._check_route_acyclic(typ, route)

        # 并行子路线递归校验：不允许嵌套 parallel / wait_until；资源已注册且 cap≥1
        for typ in self.cfg.routes:
            for sub_name, sub_route in self.cfg.parallel.get(typ, {}).items():
                for step in sub_route:
                    if step.parallel:
                        raise ModelConfigError(
                            f"parallel[{typ}.{sub_name}].{step.name}: v1 不允许子路线再嵌 parallel")
                    if step.wait_until:
                        raise ModelConfigError(
                            f"parallel[{typ}.{sub_name}].{step.name}: v1 子路线不允许 wait_until")
                    for k in (step.acquire + step.hold + step.release):
                        if k not in caps:
                            raise ModelConfigError(
                                f"parallel[{typ}.{sub_name}].{step.name} 引用了未注册资源 "
                                f"{k!r}，可用：{sorted(caps)}")
                        if caps[k] < 1:
                            raise ModelConfigError(
                                f"parallel[{typ}.{sub_name}].{step.name} 所需资源容量为 0：{k}")
                self._check_route_acyclic(typ, sub_route,
                                          require_empty_at_end=False,
                                          scope=f"parallel[{typ}.{sub_name}]")

    def _iter_steps(self):
        """遍历全部工序步（主路线 + 并行子路线），产出 (标签, StepDef)。

        标签形如 `route[B32].rebar_bind` / `parallel[B32].bind_top.<步名>`，直接进报错信息。
        """
        for typ, route in self.cfg.routes.items():
            for st in route:
                yield f"route[{typ}].{st.name}", st
        for typ, subs in self.cfg.parallel.items():
            for sub_name, sub in subs.items():
                for st in sub:
                    yield f"parallel[{typ}.{sub_name}].{st.name}", st

    def _validate_load_marks(self) -> None:
        """校验 `StepDef.at` 声明的荷载位置是**轨道节点**。

        与 `_load_pickup` 的运行时闸门同一个口径：荷载的位置要么是某条轨道上的
        节点，要么是"没有位置"（`jig`/`bed` 这类只有数量、没有"在哪"的容量池）。
        `at` 写的正是前者，静态就能查出来 —— 否则这一步要等龙门吊真去取件才炸，
        报的还是"够不着"，看不出病根在配置。
        """
        nodes = {n for td in self.cfg.tracks.values() for n in td.positions}
        for label, st in self._iter_steps():
            if st.at and st.at not in nodes:
                raise ModelConfigError(
                    f"{label}: at={st.at!r} 不是任何轨道上的节点"
                    f"（已定义轨道节点：{sorted(nodes)}）—— 荷载的位置只能落在轨道节点上，"
                    f"否则将来搬运它的移动体够不着")

    def _validate_moves(self) -> None:
        """校验 move 步引用与轨道/移动体定义的一致性（主路线与并行子路线统一）。"""
        base_keys = set(self._caps_base)
        scan = [(label, st) for label, st in self._iter_steps() if st.move]
        # 带 `empty_by_gantry` 的池：空台座可以被搬到别的线，运行时重定位轨道。
        # 对这些池，不再要求"每台成员的 home track 上都有候选位"。
        relocatable_pools = {
            str(st.move.get("mover"))
            for _label, st in scan
            if st.move.get("empty_by_gantry") and str(st.move.get("mover")) in self.cfg.mover_pools
        }

        for label, st in scan:
            mv_name = st.move["mover"]
            # `to_bound` 的步没有静态目标位：去的是本梁绑定的那台车**此刻**在哪，
            # 运行时才解得出 → 这里的 to 相关校验全跳过，由 `_exec_move` 的运行时
            # 轨道闸门兜底（口径与取件点一致）。
            to_spec = st.move.get("to")
            to_list = [] if to_spec is None else (
                [to_spec] if isinstance(to_spec, str) else list(to_spec))
            pickup = st.move.get("from")
            pool = self.cfg.mover_pools.get(mv_name)
            # bind：登车时从池里挑一台并绑定给本梁（非池名没有"挑一台"的语义）
            if st.move.get("bind") and pool is None:
                raise ModelConfigError(
                    f"{label}: move.bind=true 只能用在移动体池上；"
                    f"mover={mv_name!r} 不是池名（已定义池 {sorted(self.cfg.mover_pools)}）")
            # occupy：到达后要占用"与目标节点同名"的资源 → 每个候选位都必须有 cap-1 资源
            if st.move.get("occupy"):
                for node in to_list:
                    cap = self._caps.get(node)
                    if cap is None:
                        raise ModelConfigError(
                            f"{label}: move.occupy=true 要求每个候选位都有同名资源，"
                            f"缺少 {node!r}；请把该站点注册成独立资源"
                            f"（process/scenario 里 resources.{node} = 1）")
                    if cap != 1:
                        raise ModelConfigError(
                            f"{label}: 候选位 {node!r} 的同名资源容量为 {cap}，"
                            f"occupy 要求每个候选位是 cap-1 资源")
            if pool is not None:
                # 移动体池：move 步引用池名 → 池内每台车都须满足 from/to/轨道
                if mv_name in base_keys:
                    raise ModelConfigError(
                        f"{label}: 移动体池名 {mv_name!r} 与普通资源键冲突，请改名")
                if mv_name in self.cfg.movers:
                    raise ModelConfigError(
                        f"{label}: 移动体池名 {mv_name!r} 与移动体重名，请改名")
                if not pool:
                    raise ModelConfigError(f"{label}: 移动体池 {mv_name!r} 为空")
                for member in pool:
                    if member not in self.cfg.movers:
                        raise ModelConfigError(
                            f"{label}: 移动体池 {mv_name} 引用了未定义移动体 {member!r}；"
                            f"已定义 {sorted(self.cfg.movers)}")
                    self._check_mover_move(label, member, to_list, pickup,
                                           relocatable=mv_name in relocatable_pools)
                continue
            if mv_name not in self.cfg.movers:
                raise ModelConfigError(
                    f"{label}: 引用未定义移动体 {mv_name!r}；已定义 {sorted(self.cfg.movers)}")
            if mv_name in base_keys:
                raise ModelConfigError(
                    f"{label}: 移动体名 {mv_name!r} 与普通资源键冲突，请改名")
            self._check_mover_move(label, mv_name, to_list, pickup)

    @staticmethod
    def _parking_key_for_zone(zone: str) -> str:
        """与 `godot/scripts/util/generator_util.gd` 的 `parking_resource_key` 同口径。"""
        return "parking_" + (zone or "default")

    def _validate_parking(self) -> None:
        """停车区：容量正、每台台座都能找到自己的停车区。

        停车区由**布局的返回线长度**推出来（见 `GeneratorUtil.parking_capacities`），
        配置里只以 `resources.parking_<zone>` 的形式出现。这里不重算容量，
        只保证"算出来的东西能用"：
          · 容量必须 > 0（0 会让台座永远等不到位，watchdog 之前一直空转）；
          · 池里的每台台座都必须映射到一个具体停车区（多工区时不能猜）。
        没有 `parking_*` 资源 = 旧模型，全部跳过。
        """
        s = self.cfg.scenario
        keys = sorted(str(k) for k in s.extra_resources
                      if str(k).startswith("parking_"))
        if not keys:
            self._pallet_parking = {}
            self._pallet_len = {}
            return
        errs: list[str] = []
        for k in keys:
            cap = float(s.extra_resources.get(k, 0))
            if cap <= 0:
                errs.append(f"停车区 {k!r} 的返回线长度为 {cap:g} m，必须 > 0")
        mapped: dict[str, str] = {}
        for lid, ln in self.cfg.lines.items():
            pname = ln.pallet_pool
            if not pname:
                continue
            key = self._parking_key_for_zone(ln.zone)
            if key not in keys:
                if len(keys) == 1:
                    key = keys[0]
                else:
                    errs.append(
                        f"产线 {lid}: 台座池 {pname!r} 找不到停车区 {key!r}"
                        f"（已定义 {keys}）")
                    continue
            for m in self.cfg.mover_pools.get(pname, ()):
                mapped[str(m)] = key
        # 没有挂到产线上的老式台座池：只有一个停车区时才允许兜底，多个就让用户说清楚。
        for pname, members in self.cfg.mover_pools.items():
            if not (str(pname) == "pallet" or str(pname).startswith("pallet_")):
                continue
            for m in members:
                if str(m) in mapped:
                    continue
                if len(keys) == 1:
                    mapped[str(m)] = keys[0]
                else:
                    errs.append(
                        f"台座池 {pname!r} 的台座 {m!r} 找不到停车区："
                        f"本配置有多个停车区 {keys}，请给台座池指定所属产线/工区")
        # 动态占位要每台车自己的长度：缺了就没法算它占多少米。
        pallet_len: dict[str, float] = {}
        for p, key in mapped.items():
            mv = self.cfg.movers.get(p)
            lm = float(getattr(mv, "length_m", 0.0)) if mv is not None else 0.0
            if lm <= 0.0:
                errs.append(f"台座 {p!r} 缺 length_m（台车沿轨长度）：停车区按实际长度"
                            f"动态占位，不能用一个平均长度代替")
                continue
            cap = float(s.extra_resources.get(key, 0.0))
            if lm > cap + 1e-9:
                errs.append(f"台座 {p!r} 长 {lm:g} m，超过停车区 {key!r} 的 "
                            f"{cap:g} m，永远停不进去")
                continue
            pallet_len[p] = lm
        if errs:
            raise ModelConfigError("停车区配置错误：\n- " + "\n- ".join(errs))
        self._pallet_parking = mapped
        self._pallet_len = pallet_len

    def _validate_line_buffer(self) -> None:
        """线上循环模型：按布局算出每条线的起始位/槽位/末端与初始台座。

        静态计划放在构造期（测试可直接断言）；`run_replication` 只做运行时绑定。

        起始位口径（首版固化）：**本线第一个 pallet 站**，不是轨道环首 ——
        有的线环首是模板站（如 xx 的 L02：`form2 → pallet2`），拿环首会把起始位
        算成模板站，`start_idle` 永远为空，该线永远等不到台座。
        """
        if not self._line_buffer_mode:
            return
        if not self._pallet_parking:
            raise ModelConfigError(
                "pallet_return_mode='line_buffer' 需要 resources.parking_<zone> "
                "提供返回轨长度；当前配置没有 parking_* 资源")

        self._station_line = {}
        self._line_track = {}
        self._line_start_node = {}
        self._line_end_node = {}
        self._line_slots = {}
        self._line_slot_aliases = {}
        self._line_node_slot = {}
        self._line_local_pallets = {}
        self._start_pallet_plan = {}
        self._pallet_line = {}
        self._pallet_initial_state = {}
        errs: list[str] = []

        for lid, ln in self.cfg.lines.items():
            lid = str(lid)
            for sid in ln.stations:
                self._station_line[str(sid)] = lid

        # 产线上的**停靠站**：模板/养护/张拉等。它们不一定有台座起始点
        # （如 xx L02 的 cure2 在 45m，没有 pallet 站），但载梁台座要开过去；
        # 不进槽位的话，`_clear_range` 的 from 映射到 -1，中间的空台座不会被推，
        # 回放里就变成载梁台座从 2/3/4# 身上穿过去。
        # 路由里的 move to/from 节点就是这些停靠点的权威来源。
        stop_nodes: set[str] = set()
        for route in self.cfg.routes.values():
            for st in route:
                mv = getattr(st, "move", {}) or {}
                for key in ("to", "from"):
                    val = mv.get(key)
                    if isinstance(val, str):
                        stop_nodes.add(val)
                    elif val:
                        stop_nodes.update(str(x) for x in val)

        for lid, ln in self.cfg.lines.items():
            lid = str(lid)
            members = [str(m) for m in self.cfg.mover_pools.get(ln.pallet_pool, ())
                       if str(m) in self.cfg.movers]
            local = [m for m in members
                     if str(self.cfg.movers[m].start) in self._station_line
                     and self._station_line[str(self.cfg.movers[m].start)] == lid]
            track = self._line_track_for(lid, local)
            if track == "" or track not in self.cfg.tracks:
                if local:
                    errs.append(
                        f"产线 {lid}: 台座池 {ln.pallet_pool!r} 的台座找不到轨道")
                continue
            td = self.cfg.tracks[track]
            positions = [str(n) for n in td.positions]
            local_starts = {str(self.cfg.movers[m].start) for m in local}

            # 槽位 = **物理位置**，不是节点名。生成器把“模板/养护与台座同位”
            # 的轨道边写成 0.01m（L03 是 0.5m）；用一个小的并查集把这类节点
            # 并进同一个槽位。找不到台座起始点的位置（纯模板/养护）不单独
            # 当停车格 —— 空台座只能停在有 pallet 站的位置。
            n_pos = len(positions)
            parent = list(range(n_pos))

            def _find(i: int) -> int:
                while parent[i] != i:
                    parent[i] = parent[parent[i]]
                    i = parent[i]
                return i

            def _union(i: int, j: int) -> None:
                ri, rj = _find(i), _find(j)
                if ri != rj:
                    parent[rj] = ri

            for i in range(n_pos):
                j = (i + 1) % n_pos
                if str(getattr(td, "kind", "")) != "ring" and j == 0:
                    continue
                if _edge_len_m(td, positions[i], positions[j]) <= _SLOT_MERGE_TOL_M:
                    _union(i, j)
            groups: dict[int, list[int]] = {}
            for i in range(n_pos):
                groups.setdefault(_find(i), []).append(i)
            slots: list[str] = []
            slot_aliases: list[list[str]] = []
            node_slot: dict[str, int] = {}
            for root in sorted(groups, key=lambda r: min(groups[r])):
                aliases = [positions[i] for i in sorted(groups[root])]
                rep = next((a for a in aliases if a in local_starts), "")
                # 模板/养护/张拉等停靠站没有台座起始点，但也是物理停靠位 —— 不能丢。
                is_stop = any(a in stop_nodes for a in aliases)
                if rep == "" and not is_stop:
                    continue
                if rep == "":
                    rep = aliases[0]
                idx = len(slots)
                slots.append(rep)
                slot_aliases.append(aliases)
                for a in aliases:
                    node_slot[a] = idx

            self._line_track[lid] = track
            self._line_slots[lid] = slots
            self._line_slot_aliases[lid] = slot_aliases
            self._line_node_slot[lid] = node_slot
            if slots:
                self._line_start_node[lid] = slots[0]
                self._line_end_node[lid] = slots[-1]
            else:
                # 本线没有 pallet 站：允许缓冲台座直接进第一个本线工位（首版口径）。
                start = next((str(n) for n in positions
                              if self._station_line.get(str(n)) == lid), "")
                self._line_start_node[lid] = start
                self._line_end_node[lid] = start
            self._line_local_pallets[lid] = local
            for m in local:
                self._pallet_line[m] = lid

            # 一个物理槽位只能停一台台座；两台起始点落在同一槽位是布局错误。
            seen_slots: dict[int, str] = {}
            for m in local:
                si = node_slot.get(str(self.cfg.movers[m].start), -1)
                if si < 0:
                    continue
                if si in seen_slots:
                    errs.append(
                        f"产线 {lid}: 台座 {seen_slots[si]} 与 {m} 的初始位置"
                        f"在同一个物理槽位（{slots[si]}）")
                else:
                    seen_slots[si] = m

            start_pallet = next(
                (m for m in local
                 if str(self.cfg.movers[m].start) == self._line_start_node[lid]),
                "")
            if start_pallet == "" and slots:
                start_pallet = next(
                    (m for m in local
                     if node_slot.get(str(self.cfg.movers[m].start), -1) == 0),
                    "")
            self._start_pallet_plan[lid] = start_pallet
            for m in local:
                self._pallet_initial_state[m] = (
                    "start_idle" if m == start_pallet else "ahead")

        # 没挂到产线上的老式台座池：没有槽位，只能直接进缓冲。
        for p in self._pallet_parking:
            if p in self._pallet_initial_state:
                continue
            self._pallet_initial_state[p] = "ahead"

        if errs:
            raise ModelConfigError("线上循环模型配置错误：\n- " + "\n- ".join(errs))

    def _line_track_for(self, lid: str, local: list[str]) -> str:
        for m in local:
            tid = str(self.cfg.movers[m].track)
            if tid in self.cfg.tracks:
                return tid
        for tid, td in self.cfg.tracks.items():
            if any(self._station_line.get(str(n)) == lid for n in td.positions):
                return str(tid)
        return ""

    # ------------------------------------------------------------------
    # 荷载：位置解析 + 两个写入口
    # ------------------------------------------------------------------
    def _track_of(self, mover: str) -> str:
        """移动体此刻所在的轨道（运行时可能被重定位到别的线）。"""
        return self._mover_track.get(mover, self.cfg.movers[mover].track)

    def _set_mover_pos(self, mover: str, node: str, t: float,
                       collector: StatsCollector, reason: str = "",
                       track: str = "") -> None:
        """移动体瞬时位置：**所有 0h 位移都从这里走**。

        只有"没有轨道段可走"的位移才需要它：空台座调度、ahead 前进、回缓冲、
        跨线重定位。载运/空驶的真实走行由段事件表达，不在这里发，避免两套位置
        来源在同一时刻各说各话（回放优先级：段内插值 > mover_pos）。
        """
        if node == "":
            return
        old_node = self._mover_pos.get(mover)
        old_track = self._track_of(mover)
        if track != "":
            self._mover_track[mover] = track
        self._mover_pos[mover] = node
        if old_node != node or self._track_of(mover) != old_track:
            collector.on_mover_pos(mover, node, t, self._track_of(mover), reason)

    def load_place(self, load_id: str) -> Optional[str]:
        """荷载此刻在哪 —— **裸查表**，不做轨道闸门。

        在载体上时读载体的实时位置（`_mover_pos`），否则读它停着的节点。
        **位置只存一份**：`Load.node` 在上了载体之后就是 None，避免载体一开走
        `node` 就过期（两边都存迟早漂开）。

        返回 None = 没有位置可言：要么这荷载还没进场，要么它此刻在 `jig`/`bed`
        这类**只有数量、没有"在哪"**的容量池上。那不等于悬空 —— 见 `Load` 的 docstring。
        """
        load = self._loads.get(load_id)
        if load is None:
            return None
        return self._mover_pos[load.carrier] if load.carrier else load.node

    def _load_id(self, beam: str, key: str) -> str:
        """产出物 key → 运行时 load id。空 key = 主梁（id 就是梁号）。"""
        k = (key or "").strip()
        return beam if k == "" else f"{beam}:{k}"

    def _bound_allowed(self, key: str, allowed: set[str]) -> bool:
        """绑定实体是否允许交回：声明了池/工位名，或其成员属于已声明的池。"""
        if key in allowed:
            return True
        for pname, members in self.cfg.mover_pools.items():
            if key in members and pname in allowed:
                return True
        return False

    def _required_bound(self, want: set[str]) -> list[str]:
        """hand_off_bound 里**必须实际交回**的键。

        池名只是"允许该池成员交回"的声明，不要求池槽句柄本身存在：
        line_buffer 领台座走 `_claim_line_buffer_pallet`，根本不占池槽。
        """
        return [k for k in want if k not in self.cfg.mover_pools]

    def _load_pickup(self, mv_name: str, load_id: str) -> Optional[str]:
        """取件点 = 荷载此刻的位置，过一道**轨道闸门**。

        第 13 条之前这里是 `_beam_location()`：扫 `bound`/`held` 找"有位置的载体"
        **现算**出来 —— 现算的规则和 SimPy 那本账各自演化、没人负责对齐，
        `to_truck` 那个 bug（装车没有吊运动作）就死在这条缝里。
        现在直接读荷载状态，闸门只剩"够不着"这一条：

        解出来的节点必须在本移动体的轨道上；不满足是**配置/拓扑错误**（如台车停在
        龙门吊轨上没有的节点），**直接报错、不静默退回"从当前位置出发"** ——
        静默做错事正是那个 bug 藏了几百小时的原因。见 godot/TODO.md 第 11 / 13 条。
        """
        node = self.load_place(load_id)
        if node is None:
            return None
        track = self._track_of(mv_name)
        pos = self.cfg.tracks[track].positions
        if node not in pos:
            load = self._loads[load_id]
            raise ModelConfigError(
                f"{load_id}: 取件点解析到 {node!r}（载体 {load.carrier or '无'}），"
                f"不在移动体 {mv_name} 的轨道 {track} 上 "
                f"{list(pos)} —— 荷载在移动体到不了的地方（配置/拓扑有错）")
        return node

    def _attach(self, load: "Load", carrier: str, t: float, collector: StatsCollector) -> None:
        """荷载上车 / 挂钩 —— 写 `Load` 的两处之一。

        `node` 置 None：位置改从载体读，**不存两份**。
        `since` = 上车时刻。取件点（从哪儿起的）在改 `carrier` **之前**读出来，
        只报给事件，不进实体 —— 那是过程、不是状态。

        **换载体要先脱旧车**：龙门吊把梁从移动台车上吊起来那一刻，台车就不载它了。
        不报这一次 detach，事件流里就会出现"连着上两次车"，消费侧又得自己推
        "上一个载体是什么时候不载它了" —— 那正是本条目要消灭的那类反推。
        补上之后**同一片梁的事件严格交替**（attach / detach / attach …），
        "谁载着它"可以直接读出来，不必 fold。
        """
        frm = self.load_place(load.id)
        # 上了车 = 离开 `at` 声明的那个位置。胎架资源早一步释放不影响这里：
        # 位置只在荷载真被吊走时释放，否则下一个骨架会被放到同一张胎架上。
        if load.carrier is None and load.node is not None:
            self._place_release(load.id, load.node)
        if load.carrier is not None and load.carrier != carrier:
            collector.on_load_detached(load.id, load.kind, frm, t)
        load.carrier = carrier
        load.node = None
        load.since = t
        collector.on_load_attached(load.id, load.kind, carrier, frm, t)

    def _detach(self, load: "Load", node: str, t: float, collector: StatsCollector) -> None:
        """荷载放下 / 脱钩 —— 写 `Load` 的另一处。"""
        load.carrier = None
        load.node = node
        load.since = t
        collector.on_load_detached(load.id, load.kind, node, t)

    def _place_release(self, load_id: str, node: str) -> None:
        """荷载离开 `node`：释放位置，并唤醒等在这个位置上的梁。

        资源账本（`occ_release`）**不**调用这里 —— 胎架绑扎完释放资源时，骨架
        还在胎架上；只有 `_attach`（被吊走）或 `at` 改到别的节点才释放位置。
        """
        if self._place_owner.get(node) != load_id:
            return
        self._place_owner.pop(node, None)
        for ev in self._place_waiters.pop(node, []):
            if not ev.triggered:
                ev.succeed()

    def _place_acquire(self, env, load_id: str, node: str):
        """等 `node` 位置空出来，再记到本梁名下（同一片梁可重入）。

        这一步是**可等待的**：资源已经拿到、但上一片梁还停在同一个胎架上时，
        新梁必须先等它被吊走。位置占用和资源占用是两本账，不能因为 jig 资源
        提前释放就把同一个位置再发一次。
        """
        while True:
            holder = self._place_owner.get(node)
            if holder is None or holder == load_id:
                break
            ev = env.event()
            self._place_waiters.setdefault(node, []).append(ev)
            yield ev
        # 同一片梁从 A 挪到 B：先把它在 A 的位置还掉（`at` 改声明）。
        for other, owner in list(self._place_owner.items()):
            if owner == load_id and other != node:
                self._place_release(load_id, other)
        self._place_owner[node] = load_id

    def _mark_load_at(self, load_id: str, node: str, t: float,
                      collector: StatsCollector) -> None:
        """把荷载放到某个节点上 —— `Load` 的**第三处写入口**（`StepDef.at`）。

        前两处（`_attach` / `_detach`）写的是**搬运的结果**：移动体把它带到了哪儿。
        这一处写的是**工序的陈述**："骨架绑扎完了，此刻在胎架上"。物理上一个是被搬、
        一个是待着，但记的是同一个字段，所以规矩得一样：

        - **在载体上就不认这条陈述**。位置只存一份（见 `Load` 的 docstring）：上了车
          就只读载体。此时若声明的节点与载体此刻的位置**对不上**，是配置在说一件不
          成立的事 → 直接报错；若对得上则什么都不做（陈述为真，但已经记着了）。
          这一条不是洁癖：以前"同一个事实两份记录"漂开的代价就是第 11 条那个 bug。
        - **报事件（`load_placed`）**。位置**真的变了**才报 —— 上面两个早退分支什么都不报。
          曾经这里是不报的，理由是"事件流只由真实搬运产生"；代价是消费侧
          （`godot/` 回放）读不到"荷载停在哪个节点"，只能从**资源账本**反推，
          于是台账与 `Load.node` 漂开的那段（台车已占模板位、骨架还压在胎架上）
          被画成"梁已经在模板上" —— 见 godot/TODO.md 第 13 条。
          载体的语义不受影响：attach/detach 仍严格交替，`placed` 是另一种事件，
          不参与那套交替（`tests/test_load.py` 第 1 条按 action 过滤后照断）。
        - **位置占用独立于资源占用**：`at` 的位置由 `_place_acquire` 先等到空，
          才写到这里；`_place_owner` 一直占到 `_attach`（被吊走）。资源账本
          （jig 等容量池）提前释放**不会**释放位置。
        - `_loads` 里没登记的荷载直接忽略 —— 配置在描述一件引擎还不知道的东西，
          这里没有报错的立场（`load_place` 同样查不到就返回 None）。
        """
        load = self._loads.get(load_id)
        if load is None:
            return
        if load.carrier is not None:
            at_now = self._mover_pos[load.carrier]
            if at_now != node:
                raise ModelConfigError(
                    f"[{load_id}] 工序声明它在 {node!r}，可它正被 {load.carrier} 载着、"
                    f"此刻在 {at_now!r} —— 荷载的位置只存一份，两个说法对不上是配置错了")
            return
        if load.node == node:
            return              # 位置没变：同一条陈述重复出现时不重复报事件
        holder = self._place_owner.get(node)
        if holder not in (None, load.id):
            raise ModelConfigError(
                f"[{load.id}] 工序声明它在 {node!r}，但这个位置还占着 {holder!r} —— "
                f"`at` 的位置占用应该在 `_place_acquire` 里等空出来")
        load.node = node
        load.since = t
        collector.on_load_placed(load.id, load.kind, node, t)

    def _pickup_node(self, mv_name: str, frm) -> str:
        """取件点：单点名直接用；数组则取**本车轨道上的第一个候选**
        （多线各自成环 → 各回各线的起点）；都没有就退回第一个。"""
        if isinstance(frm, str):
            return frm
        tr = self.cfg.tracks[self._track_of(mv_name)].positions
        for t in frm:
            if str(t) in tr:
                return str(t)
        return str(frm[0])

    def _deadhead_len(self, mover: str, to: str) -> float:
        """mover 当前位置沿环(顺时针)到 to 的边长和；已在 to 则为 0。"""
        return sum(l for _a, _b, l in self._route_edges(mover, to))

    def _check_mover_move(self, label: str, mv_name: str, to_list: list,
                          pickup: Optional[object], relocatable: bool = False) -> None:
        """单个移动体的 move 步一致性校验（普通移动体与池成员共用）。

        to_list / pickup_list = 目标位 / 取件点候选（单个时是长度 1 的列表）。
        多线各自成环时，一台车只能去**自己轨道上**的那几个候选 —— 所以只要有交集即可，
        不要求每个候选都在它的轨道上。
        """
        pickup_list = [] if pickup is None else (
            [pickup] if isinstance(pickup, str) else list(pickup))
        mv = self.cfg.movers[mv_name]
        td = self.cfg.tracks.get(mv.track)
        if td is None:
            raise ModelConfigError(f"{label}: 移动体 {mv_name} 引用了未定义轨道 {mv.track!r}")
        # 边长完整性/正性（track_forward_edges 内部抛错）
        self.cfg.track_forward_edges(mv.track)
        positions = td.positions
        if mv.start not in positions:
            raise ModelConfigError(
                f"{label}: 移动体 {mv_name}.start={mv.start!r} 不在轨道 "
                f"{mv.track}.positions 内 {list(positions)}")
        if mv.speed <= 0:
            raise ModelConfigError(f"{label}: 移动体 {mv_name} speed 必须 > 0，实际 {mv.speed}")
        # to 为候选位数组时，只要求"每台车在**自己的轨道上**至少有一个可用候选"
        # （多线各自成环时，一台车天然只能去本线的那几个位）
        # to_list 为空 = 这一步写的是 `to_bound`，目标运行时才知道，静态无候选可查：
        # 由 `_exec_move` 解出目标后照同样的口径兜底报错。
        on_track = [t for t in to_list if t in positions]
        if relocatable:
            # 可重定位池：成员先被 0h 搬到本片梁那条轨，静态只查"候选位真的存在"。
            all_nodes = {n for td in self.cfg.tracks.values() for n in td.positions}
            if to_list and not any(str(t) in all_nodes for t in to_list):
                raise ModelConfigError(
                    f"{label}: 移动体池 {mv_name} 的 to 候选位都不在任何轨道上：{to_list}")
            if pickup_list and not any(str(p) in all_nodes for p in pickup_list):
                raise ModelConfigError(
                    f"{label}: 移动体池 {mv_name} 的 from 候选位都不在任何轨道上：{pickup_list}")
        else:
            if to_list and not on_track:
                if len(to_list) == 1:
                    raise ModelConfigError(
                        f"{label}: 移动体 {mv_name} 的轨道 {mv.track} 无位置 {to_list[0]!r}；"
                        f"位置：{list(positions)}")
                raise ModelConfigError(
                    f"{label}: 移动体 {mv_name} 的轨道 {mv.track} 上没有 to 的任何一个候选位 "
                    f"{to_list}；位置：{list(positions)}")
            for p in pickup_list:
                if p not in positions and len(pickup_list) == 1:
                    raise ModelConfigError(
                        f"{label}: 移动体 {mv_name} 的轨道 {mv.track} 无取件点 {p!r}；"
                        f"位置：{list(positions)}")
            if pickup_list and not any(p in positions for p in pickup_list):
                raise ModelConfigError(
                    f"{label}: 移动体 {mv_name} 的轨道 {mv.track} 上没有 from 的任何一个候选位 "
                    f"{pickup_list}；位置：{list(positions)}")
        for a, b, _l in self.cfg.track_forward_edges(mv.track):
            seg = self.cfg.segment_key(mv.track, a, b)
            if seg in self._caps_base:
                raise ModelConfigError(f"{label}: 段键 {seg!r} 与资源键冲突")

    def _check_route_acyclic(
        self,
        typ: str,
        route,
        *,
        require_empty_at_end: bool = False,
        scope: Optional[str] = None,
    ) -> set[str]:
        """静态检查：任何一次新请求的锁序下标必须大于当前所有已持下标。

        与运行时语义一致：release_at="start" 在本步获取前释放；
        release_at="end" 的资源在本步（含其 acquire 阶段）仍被持有，步末才释放。
        并行步：进入时不得有继承持有，引用的子路线名必须已定义，不得命名 move；
        子路线 hold 到结束的资源必须全部列在 `hand_off` 里 —— join 后由主路线
        继续持有，主路线再用 release 归还。返回主路线结束时仍持有的资源集合。
        """
        label = scope or f"route[{typ}]"
        held: set[str] = set()
        # 注意：move.bind / move.occupy 绑定的实体**不进 held**（见 _beam_flow 的 bound 说明），
        # 因此不参与这里的锁序检查 —— 与运行时一致。
        for step in route:
            if step.parallel:
                if held:
                    raise ModelConfigError(
                        f"{label}.{step.name}: 并行步出现时仍持有资源 {sorted(held)}；"
                        f"并行子路线不继承主路线持有，请先 release")
                missing = [n for n in step.parallel
                           if n not in self.cfg.parallel.get(typ, {})]
                if missing:
                    raise ModelConfigError(
                        f"{label}.{step.name}: 引用未定义并行子路线 {missing}；"
                        f"已定义 {sorted(self.cfg.parallel.get(typ, {}))}")
                if step.name == "move":
                    raise ModelConfigError(f"{label}.{step.name}: 并行步不能命名为 move")
                hand_off = set(step.hand_off)
                union: set[str] = set()
                for name in step.parallel:
                    sub = self.cfg.parallel[typ][name]
                    sub_held = self._check_route_acyclic(
                        typ, sub, require_empty_at_end=False,
                        scope=f"parallel[{typ}.{name}]")
                    for k in sub_held:
                        if k in union:
                            raise ModelConfigError(
                                f"{label}.{step.name}: 两个分支都交回资源 {k}；"
                                f"同一资源不能被两个分支同时 hold")
                        union.add(k)
                if union != hand_off:
                    raise ModelConfigError(
                        f"{label}.{step.name}: 分支结束时交回 {sorted(union)}，"
                        f"但 hand_off={sorted(hand_off)}；两边必须一致")
                for k in hand_off:
                    if k not in self._idx:
                        raise ModelConfigError(
                            f"{label}.{step.name}: hand_off 引用了未注册资源 {k!r}")
                held |= hand_off
                continue
            if step.move:
                continue
            for k in step.release:
                if k not in held:
                    raise ModelConfigError(
                        f"{label}.{step.name}: release {k} 但并未持有")
            released_before = set(step.release) if step.release_at == "start" else set()
            held_at_acquire = held - released_before
            new = [k for k in step.acquire if k not in held_at_acquire]
            max_held = max((self._idx[k] for k in held_at_acquire), default=-1)
            for k in new:
                if self._idx[k] < max_held:
                    raise ModelConfigError(
                        f"{label}.{step.name}: 请求 {k}(锁序{self._idx[k]}) 时 "
                        f"仍持有更高锁序资源(最大{max_held})，可能造成循环等待。"
                        f"请调整该步顺序：先 release 高锁序资源再 acquire。")
            held = (held_at_acquire - set(step.release)) | set(step.hold)
        if require_empty_at_end and held:
            raise ModelConfigError(
                f"{label} 结束时应已释放全部资源，仍有 {sorted(held)}")
        return held

    # ------------------------------------------------------------------
    # 复现执行
    # ------------------------------------------------------------------
    def _track_worst_move(self, mover: str) -> float:
        """move 步最坏时长 = 整环周长 / 速度（一次 move 至多绕一圈）。

        移动体池：取各成员最坏值中的最大值（池内每台车都可能被选到）。
        """
        members = self.cfg.mover_pools.get(mover)
        if members is not None:
            # 可重定位的空台座可能被派到任意一条线；用**最长轨道**做上界，宁松勿误判死锁。
            worst = 0.0
            for m in members:
                mv = self.cfg.movers[m]
                if m in self._pallet_parking:
                    longest = max(
                        sum(l for _a, _b, l in self.cfg.track_forward_edges(t))
                        for t in self.cfg.tracks)
                    worst = max(worst, longest / (mv.speed * 3600.0))
                else:
                    worst = max(worst, self._track_worst_move(m))
            return worst
        mv = self.cfg.movers[mover]
        total_m = sum(l for _a, _b, l in self.cfg.track_forward_edges(mv.track))
        return total_m / (mv.speed * 3600.0)

    def _worst_move_h(self, step) -> float:
        """move 步最坏时长：基础=整环/speed；带取件点（from / from_bound）时
        先空驶≤1环、再载运≤1环 → ×2。"""
        h = self._track_worst_move(step.move["mover"])
        return h * 2 if ("from" in step.move or step.move.get("from_bound")) else h

    def _guard_h(self) -> float:
        """watchdog 上界：所有梁串行最悲观节拍之和（含架梁等待/走行）× 5 + 余量。

        **不能取 max**：旧实现只取单片最坏值，100 片梁的上界和 1 片一样。
        真实数据（489 片/线）在第 ~5755h 就把"还在正常生产"误判成死锁。
        取和是松，但 watchdog 本来就只是"有没有卡死"的兜底；真卡死时没有别的
        事件，SimPy 会直接跳到这个时刻，松不会拖慢检测。
        """
        total_worst = 0.0
        for item in self.cfg.demand:
            total = item.release_time
            for s in self.cfg.routes[item.beam_type]:
                if s.parallel:  # 并行块最坏路径 = 各子路线最坏时长之和的最大者
                    block = 0.0
                    for sub_name in s.parallel:
                        sub = self.cfg.parallel[item.beam_type][sub_name]
                        for ss in sub:
                            block = max(
                                block,
                                (self._worst_move_h(ss)
                                 if ss.move else _worst_of(ss.process_time)),
                            )
                    total += block
                elif s.move:
                    total += self._worst_move_h(s)
                else:
                    total += _worst_of(s.process_time)
            if item.install_h is not None:
                total = max(total, item.install_h)
            total_worst += total
        return total_worst * 5.0 + 5000.0

    def run_replication(
        self,
        rep_index: int = 0,
        collect_detail: Optional[bool] = None,
    ) -> ReplicationOutput:
        s = self.cfg.scenario
        detail = s.collect_detail if collect_detail is None else collect_detail

        env = simpy.Environment()
        # 移动体位置/走行统计：跨梁共享、每复现重置（C4 确定性兼容）
        self._mover_pos = {m: mv.start for m, mv in self.cfg.movers.items()}
        self._mover_track = {m: mv.track for m, mv in self.cfg.movers.items()}
        self._mover_stats = {}
        # 荷载表：**每复现重建**（与 _mover_pos 同待遇）。此刻全部"未进场"
        # （carrier 与 node 都是 None）—— 但那是"还没开工"，不是"悬空"，
        # 两者由"有没有过 attach/detach"区分，见 tests/test_load.py。
        self._loads = {d.beam_id: Load(id=d.beam_id) for d in self.cfg.demand}
        # `at` 位置占用：每复现重建。资源释放不释放位置，见 __init__ 注释。
        self._place_owner = {}
        self._place_waiters = {}
        # 停车区：每复现重建。没有 `_pallet_parking` = 旧模型，下面全是空表。
        self._pallet_state: dict[str, str] = {}
        self._tail_advancing: set[str] = set()
        self._pallet_claim_ev: dict[str, object] = {}
        self._pallet_return_ev: dict[str, object] = {}
        self._pallet_changed = env.event()
        # 每条线还剩多少片梁待产：用 beam_types 的 line 归属统计。
        # 剩余数 < 本线初始台座数 → 有富余台座，可以开始“线头优先排”。
        self._line_remaining = {}
        self._line_staging = {}
        for item in self.cfg.demand:
            bt = self.cfg.beam_types.get(str(item.beam_type))
            lid = str(getattr(bt, "line", "")) if bt is not None else ""
            if lid == "" or not self._line_local_pallets.get(lid):
                continue
            self._line_remaining[lid] = int(
                self._line_remaining.get(lid, 0)) + 1
        for lid, r in self._line_remaining.items():
            n = len(self._line_local_pallets.get(lid, []))
            if n > 0 and r < n:
                self._line_staging[lid] = True
        caps = self._caps
        resources: dict[str, simpy.Resource] = {}
        for key, cap in caps.items():
            if cap < 1:
                continue
            rel = s.reliability.get(key)
            if rel:
                resources[key] = (
                    ReliablePriorityResource(env, cap, *rel, self.rng,
                                             fail_priority=_FAIL_PRIORITY)
                    if self._policy.requires_priority
                    else ReliableResource(env, cap, *rel, self.rng)
                )
            else:
                resources[key] = (simpy.PriorityResource(env, cap)
                                  if self._policy.requires_priority
                                  else simpy.Resource(env, cap))

        collector = StatsCollector(record_steps=detail)
        self._pallet_buffer: dict[str, list[str]] = {}
        self._pallet_buffer_space: dict[str, simpy.Container] = {}
        # 缓冲的**连续位置**：每个缓冲键一组 [start, end, pallet] 区间，
        # 以及 pallet -> {key, start, end} 的反查表。位置只用于 trace/回放，
        # 不影响时间；分配用 first-fit，释放后空档可以复用。
        self._pallet_buffer_intervals: dict[str, list[dict]] = {}
        self._pallet_offset: dict[str, dict] = {}
        # 注意：`_pallet_line` / `_line_start_node` / `_line_track` 是**静态计划**，
        # 在 `_validate_line_buffer` 里一次算好；不能在这里清空，否则运行时
        # 回程会查不到台座属于哪条线、末端也定位不到。
        if self._line_buffer_mode:
            # 线上循环模型：返回轨只做缓冲；台座默认留在产线。
            for key in set(self._pallet_parking.values()):
                cap_m = float(self.cfg.scenario.extra_resources.get(key, 0.0))
                self._pallet_buffer_space[key] = simpy.Container(
                    env, capacity=cap_m, init=cap_m)
                self._pallet_buffer[key] = []
                self._pallet_buffer_intervals[key] = []
            self._init_line_buffer(env, collector)
        else:
            # 停车区是**按米**的动态占位：一个 simpy.Container，容量 = 返回线总长。
            parking_space: dict[str, simpy.Container] = {}
            for key in set(self._pallet_parking.values()):
                cap_m = float(self.cfg.scenario.extra_resources.get(key, 0.0))
                parking_space[key] = simpy.Container(env, capacity=cap_m, init=cap_m)
            # 旧模型：每台空闲台座都进停车区等领用。
            for pname, key in self._pallet_parking.items():
                if pname not in self.cfg.movers:
                    continue
                self._pallet_state[pname] = "waiting"
                self._pallet_claim_ev[pname] = env.event()
                first = env.event()
                first.succeed()
                self._pallet_return_ev[pname] = first
                env.process(self._pallet_agent(env, pname, key,
                    parking_space[key], collector))
        procs = []
        for item in self.cfg.demand:
            p = env.process(self._beam_flow(env, item, resources, collector))
            procs.append(p)

        all_done = simpy.events.AllOf(env, procs)
        watch = env.timeout(self._guard_h())
        simpy.events.AnyOf(env, [all_done, watch])
        env.run(until=simpy.events.AnyOf(env, [all_done, watch]))

        # 检查：beam 进程失败优先上抛；watchdog 触发 => 疑似死锁
        for p in procs:
            if p.triggered and not p.ok:
                exc = p.value
                if isinstance(exc, BaseException):
                    raise exc
                raise RuntimeError(f"梁进程失败：{exc}")
        if not all_done.triggered:
            raise ModelTimeoutError(
                f"watchdog 在 t={env.now:.1f}h 触发 —— 疑似死锁或队列无穷增长"
                f"（可按 Ctrl+C 检查日志，或调大 deadline 验证）")

        # 完工统计
        if s.completion_event == "ship":
            pick = lambda t: t[1]
        else:
            pick = lambda t: t[0]
        beam_times = []
        makespan_h = 0.0
        for item in self.cfg.demand:
            pt, sh = collector.beam_done[item.beam_id]
            beam_times.append((item.beam_id, pt, sh))
            makespan_h = max(makespan_h, pick((pt, sh)))
        if s.horizon is not None and s.horizon > makespan_h:
            makespan_h = s.horizon  # 固定窗口口径

        stats = resource_stats(collector, caps, makespan_h)
        return ReplicationOutput(
            rep_index=rep_index,
            makespan_h=makespan_h,
            beam_times=tuple(beam_times),
            resource_stats=stats,
            steps=tuple(collector.steps),
            occupancy=tuple(collector.occ),
            waits=tuple(collector.waits),
            mover_stats={m: (int(v[0]), round(v[1], 3), round(v[2], 3))
                         for m, v in self._mover_stats.items()},
            loads=tuple(collector.load_events),
            mover_positions=tuple(collector.mover_positions),
        )

    # ------------------------------------------------------------------
    # 派工：edd = 按架梁紧急度在线排序（仅排队层重排，不抢占）
    # ------------------------------------------------------------------
    def _urg_of(self, item: BeamItem) -> float:
        """紧急度值：install_h 最早 → 最优先；无 install_h 用 due_h；都没有 → 垫底。

        注意必须用 is not None 判断：install_h=0.0 是合法值（立即架梁），
        不能被 falsy 判断吞掉。
        """
        if item.install_h is not None:
            return float(item.install_h)
        if item.due_h is not None:
            return float(item.due_h)
        return float("inf")

    def _priority_of(self, item: BeamItem):
        """edd 请求优先级：全链路统一为 (float, int) tuple（越小的元组越先服务）。

        第二元 = 需求文件序，显式打破紧急度平局，使裁决全资源一致且可断言。
        """
        return (self._urg_of(item), self._seq[item.beam_id])

    def _req(self, resources, key: str, item: BeamItem):
        """把请求交给排队策略；FCFS 裸 request，EDD 带 priority（行为与旧版一致）。"""
        return self._policy.request(resources[key], item, self._priority_of)

    # ------------------------------------------------------------------
    # 停车区（龙门吊 + 停车场简化模型）
    # ------------------------------------------------------------------
    def _pallet_agent(self, env, pallet: str, key: str, space, collector):
        """一台台座的常驻生命周期：回到场 → 占一段停车空间 → 被梁领走 → 再回场。

        **停车区是按米动态占的**：这台车要多长就占多少米（`MoverDef.length_m`）。
        剩余长度不够时它就在 `returning` 等（SimPy Container 自己排队），
        所以混规格的台座也能正确共存，不需要预先算"能停几台"。
        空台座搬运由龙门吊完成且**不记时长**（`pallet_to_form` 的 `empty_by_gantry`），
        这里没有走行/吊装时间，只有等空间的真实等待。
        """
        amount = self._pallet_len[pallet]
        while True:
            # 等"这台台座回到场"（首圈直接放行：开工时台座就在场）。
            yield self._pallet_return_ev[pallet]
            self._pallet_return_ev[pallet] = env.event()
            collector.on_wait_start(key, pallet, "park", env.now)
            self._pallet_state[pallet] = "returning"
            yield space.get(amount)      # 占 amount 米；不够就等，动态排队
            collector.on_wait_served(key, pallet, env.now)
            self._pallet_state[pallet] = "parked"
            self._pallet_claim_ev[pallet] = env.event()
            self._notify_pallet(env)
            # 等某片梁来领。
            yield self._pallet_claim_ev[pallet]
            space.put(amount)            # 让出这段长度
            self._pallet_state[pallet] = "in_use"

    # ------------------------------------------------------------------
    # 线上循环模型（pallet_return_mode = "line_buffer"）
    #
    # 台座平时留在产线上；只有起始位的台座能接新梁。
    # 前方台座只能向前回收：末端 → 返回轨缓冲 → 龙门吊（0h）搬到目标线起始位。
    # ------------------------------------------------------------------
    def _init_line_buffer(self, env, collector: StatsCollector) -> None:
        self._pallet_at_start = dict(self._start_pallet_plan)
        # 正在被"等台座的梁"催去返回缓冲的末端 ahead 台座（防重复启动）。
        self._tail_advancing: set[str] = set()
        self._slot_reserved = {}
        for p, st in self._pallet_initial_state.items():
            self._pallet_state[p] = st
        # 只把**没有挂到产线上**的台座（老式池）直接送进缓冲。
        # 线上的 ahead 台座 t=0 不动 —— 它们只在后面有人要腾位置时才前进。
        for p, st in self._pallet_initial_state.items():
            if st == "ahead" and p not in self._pallet_line:
                env.process(self._enter_buffer(env, p, collector))

    # --- 槽位：按物理位置，不按节点名 -------------------------------------
    def _slot_index(self, lid: str, node: str) -> int:
        return int(self._line_node_slot.get(lid, {}).get(str(node), -1))

    def _slot_occupant(self, lid: str, idx: int, exclude: str = "") -> str:
        """这个槽位此刻被谁占着；预留也算。缓冲中的台座不占线。"""
        reserved = self._slot_reserved.get((lid, idx), "")
        if reserved and reserved != exclude:
            return str(reserved)
        for q, st in self._pallet_state.items():
            qs = str(q)
            if qs == exclude or st == "buffered":
                continue
            if st not in ("start_idle", "ahead", "in_use", "ending"):
                continue
            if self._slot_index(lid, self._mover_pos.get(qs, "")) == idx:
                return qs
        return ""

    def _slot_pushable(self, p: str) -> bool:
        """只有空闲的 ahead 台座会被推走；ending 自己在前进，in_use/start_idle 是阻塞。"""
        return self._pallet_state.get(p) == "ahead"

    # --- 富余台座：线头优先排 ---------------------------------------------
    def _staging_limit(self, lid: str) -> int:
        """可放空台座的最后一个槽位下标。

        产线**还有梁要产**时，最后一个是张拉/工作位，不能被空台座堵住；
        富余台座只排到这里之前。整条线做完（剩余=0）才允许用满。
        """
        n = len(self._line_slots.get(lid, []))
        if n == 0:
            return -1
        if int(self._line_remaining.get(lid, 0)) > 0:
            return n - 2
        return n - 1

    def _can_insert_at_head(self, lid: str, exclude: str = "") -> bool:
        """线头能不能塞进一台空台座：从 0 起找第一个空位，前面的必须全是空台座。"""
        limit = self._staging_limit(lid)
        if limit < 0:
            return False
        slots = self._line_slots.get(lid, [])
        free = -1
        for i in range(0, limit + 1):
            if self._slot_occupant(lid, i, exclude) == "":
                free = i
                break
        if free < 0:
            return False
        for j in range(0, free):
            q = self._slot_occupant(lid, j, exclude)
            if q == "":
                continue
            if self._pallet_state.get(q) not in ("start_idle", "ahead"):
                return False
        return True

    def _insert_at_head(self, p: str, lid: str, env, collector,
                        from_buffer: bool = False) -> bool:
        """把 p 放到线头；原线头空台座向线尾方向让一格（只让空台座）。"""
        if not self._line_staging.get(lid):
            return False
        if not self._can_insert_at_head(lid, exclude=p):
            return False
        slots = self._line_slots.get(lid, [])
        limit = self._staging_limit(lid)
        free = -1
        for i in range(0, limit + 1):
            if self._slot_occupant(lid, i, p) == "":
                free = i
                break
        if free < 0:
            return False
        # 从高往低挪：free-1 → free，…，0 → 1；只推空台座。
        for j in range(free - 1, -1, -1):
            q = self._slot_occupant(lid, j, p)
            if q == "":
                continue
            self._place_pallet_on_line(q, lid, slots[j + 1], env.now,
                                       collector, "stage_push")
            self._pallet_state[q] = "ahead"
        # p 从缓冲里拿走（如果是缓冲台座），释放它的米数。
        if from_buffer:
            key = str(self._pallet_parking.get(p, ""))
            qbuf = self._pallet_buffer.get(key)
            if qbuf is not None and p in qbuf:
                qbuf.remove(p)
            space = self._pallet_buffer_space.get(key)
            if space is not None:
                space.put(float(self._pallet_len.get(p, 0.0)))
            self._free_buffer_offset(p)
        self._pallet_line[p] = lid
        self._pallet_state[p] = ("start_idle"
                                 if int(self._line_remaining.get(lid, 0)) > 0
                                 else "ahead")
        if self._pallet_state[p] == "start_idle":
            self._pallet_at_start[lid] = p
        else:
            self._pallet_at_start[lid] = ""
        self._place_pallet_on_line(p, lid, slots[0], env.now, collector,
                                   "stage_head")
        self._notify_pallet(env)
        return True

    def _stage_line_head(self, lid: str, env, collector) -> None:
        """富余/完工后，把本线在缓冲里的空台座按“线头优先”搬回线上。"""
        if not self._line_staging.get(lid):
            return
        key = self._parking_key_for_zone(
            str(self.cfg.lines[lid].zone) if lid in self.cfg.lines else "")
        q = self._pallet_buffer.get(key)
        if q is None:
            return
        while True:
            pick = ""
            for p in list(q):
                if str(self._pallet_line.get(p, "")) != lid:
                    continue
                if not self._buffered_pallet_ok(lid, str(p)):
                    continue
                pick = str(p)
                break
            if pick == "":
                break
            if not self._insert_at_head(pick, lid, env, collector,
                                        from_buffer=True):
                break
            self._notify_pallet(env)

    def _try_stage_returning(self, p: str, lid: str, env, collector) -> bool:
        """卸梁后的空台座：如果本线在整理阶段，直接回线头，不进缓冲。"""
        if not self._line_staging.get(lid):
            return False
        return self._insert_at_head(p, lid, env, collector, from_buffer=False)

    def _note_beam_done(self, item: BeamItem, env, collector) -> None:
        """一篇梁产完：剩余量减一；降到少于线上台座数就开始“线头优先排”。"""
        bt = self.cfg.beam_types.get(str(item.beam_type))
        lid = str(getattr(bt, "line", "")) if bt is not None else ""
        if lid == "" or lid not in self._line_remaining:
            return
        n = max(0, int(self._line_remaining.get(lid, 0)) - 1)
        self._line_remaining[lid] = n
        if not self._line_staging.get(lid):
            cap = len(self._line_local_pallets.get(lid, []))
            if cap > 0 and n < cap:
                self._line_staging[lid] = True
        self._stage_line_head(lid, env, collector)

    def _move_to_slot(self, env, p: str, lid: str, idx: int,
                      reason: str, collector: StatsCollector) -> None:
        node = self._line_slots[lid][idx]
        self._place_pallet_on_line(p, lid, node, env.now, collector, reason)
        self._notify_pallet(env)

    def _reserve_range(self, lid: str, lo: int, hi: int, requester: str) -> None:
        for i in range(lo + 1, hi + 1):
            self._slot_reserved[(lid, i)] = requester

    def _release_range(self, lid: str, lo: int, hi: int, requester: str) -> None:
        for i in range(lo + 1, hi + 1):
            if self._slot_reserved.get((lid, i)) == requester:
                self._slot_reserved.pop((lid, i), None)

    def _kick_to_buffer(self, env, p: str, collector: StatsCollector) -> None:
        """把线尾的 ahead 台座送去缓冲（0h）；缓冲满时它停在末端等。"""
        if self._pallet_state.get(p) in ("buffered", "ending"):
            return
        env.process(self._enter_buffer(env, p, collector))

    def _clear_last_slot(self, env, lid: str, requester: str,
                         collector: StatsCollector):
        """当前不在槽位上的空台座要回末端时，先把末端腾出来。

        末端已经有 `ending` 在等缓冲时直接返回 —— 允许叠着等（末端是排队区）。
        """
        slots = self._line_slots.get(lid, [])
        if not slots:
            return
        last = len(slots) - 1
        while True:
            q = self._slot_occupant(lid, last, requester)
            if q == "":
                return
            # 已经在末端等缓冲的空台座可以**叠着等**（旧模型也是这样）：
            # 否则缓冲一满，最后一个格位就被它长期占死，后面的载梁台座永远进不来。
            if self._pallet_state.get(q) == "ending":
                return
            if not self._slot_pushable(q):
                yield self._pallet_changed
                continue
            self._kick_to_buffer(env, q, collector)
            yield self._pallet_changed

    def _can_stack_at_end(self, lid: str, hi: int, requester: str) -> bool:
        """hi 之后的空台座能不能直接让到末端排队（后面没有载梁台座挡路）。

        `ending`（回程中）和 `ahead`（空闲待命）都算空台座；`in_use` /
        `start_idle` 是载梁/占位，不能让空车从它头上越过去。
        """
        slots = self._line_slots.get(lid, [])
        for j in range(hi + 1, len(slots)):
            q = self._slot_occupant(lid, j, requester)
            if q == "":
                continue
            if self._pallet_state.get(q) not in ("ahead", "ending"):
                return False
        return True

    def _stack_at_end(self, env, p: str, lid: str,
                      collector: StatsCollector) -> None:
        """把一台空台座让到末端排队（末端允许多台叠着等缓冲）。"""
        n = len(self._line_slots[lid])
        st = self._pallet_state.get(p)
        self._move_to_slot(env, p, lid, n - 1,
                           "ending" if st == "ending" else "push", collector)
        if st == "ahead":
            # ahead 没有自己的回程进程；送到末端后要正式排进缓冲队列。
            self._kick_to_buffer(env, p, collector)

    def _clear_range(self, env, lid: str, from_idx: int, to_idx: int,
                     requester: str, collector: StatsCollector):
        """把 (from_idx, to_idx] 清空，并给 requester 预留整段路径。

        空台座（`ahead` / `ending`）按 no-overtaking 整块前移；`in_use` /
        `start_idle` 是阻塞，等 `_pallet_changed` 再看。缓冲满时，空台座可以
        直接叠到末端排队（末端允许多台），避免把 cure 位长期堵死。
        """
        slots = self._line_slots.get(lid, [])
        if from_idx < 0 or to_idx < 0 or to_idx <= from_idx or to_idx >= len(slots):
            return
        n = len(slots)
        while True:
            hi = -1
            occ = ""
            for i in range(to_idx, from_idx, -1):
                q = self._slot_occupant(lid, i, requester)
                if q:
                    hi, occ = i, q
                    break
            if hi < 0:
                break
            if not self._slot_pushable(occ):
                # 缓冲满时，空台座（回程 `ending` / 待命 `ahead`）可以叠到末端
                # 排队：否则它会把 cure 位长期堵死，而缓冲里可能全是别的规格、
                # 没人来领。只允许后面没有载梁台座的情况，避免“空车超过载梁车”。
                if (self._pallet_state.get(occ) in ("ahead", "ending")
                        and hi < n - 1
                        and self._can_stack_at_end(lid, hi, requester)):
                    self._stack_at_end(env, occ, lid, collector)
                    continue
                yield self._pallet_changed
                continue
            free = -1
            for j in range(hi + 1, n):
                if self._slot_occupant(lid, j, requester) == "":
                    free = j
                    break
            if free < 0:
                # 右边没有空位，但这个空台座可以直接叠到末端排队（末端允许多台）。
                if (hi < n - 1 and self._can_stack_at_end(lid, hi, requester)):
                    self._stack_at_end(env, occ, lid, collector)
                    continue
                tail = self._slot_occupant(lid, n - 1, requester)
                if tail != "" and self._slot_pushable(tail):
                    self._kick_to_buffer(env, tail, collector)
                yield self._pallet_changed
                continue
            # 把 [hi, free-1] 整块右移一格（从高往低，保证不倒车/不超车）。
            blocked = False
            for j in range(free - 1, hi - 1, -1):
                q = self._slot_occupant(lid, j, requester)
                if q != "" and not self._slot_pushable(q):
                    blocked = True
                    break
            if blocked:
                yield self._pallet_changed
                continue
            for j in range(free - 1, hi - 1, -1):
                q = self._slot_occupant(lid, j, requester)
                if q == "" or q == requester:
                    continue
                self._move_to_slot(env, q, lid, j + 1, "push", collector)
        self._reserve_range(lid, from_idx, to_idx, requester)

    def _advance_empty(self, env, p: str, collector: StatsCollector):
        """卸梁后的空台座沿本线向前走（0h），每格先腾位置；到末端进缓冲。"""
        lid = self._pallet_line.get(p, "")
        slots = self._line_slots.get(lid, [])
        if not lid or not slots:
            yield from self._enter_buffer(env, p, collector)
            return
        self._pallet_state[p] = "ending"
        self._notify_pallet(env)   # 状态变了：可能有人正等这个位置腾出来
        while self._pallet_state.get(p) == "ending":
            cur = self._slot_index(lid, self._mover_pos.get(p, ""))
            if cur < 0:
                yield from self._clear_last_slot(env, lid, p, collector)
                break
            if cur >= len(slots) - 1:
                break
            nxt = cur + 1
            yield from self._clear_range(env, lid, cur, nxt, p, collector)
            if self._pallet_state.get(p) != "ending":
                self._release_range(lid, cur, nxt, p)
                return
            self._move_to_slot(env, p, lid, nxt, "ending", collector)
            self._release_range(lid, cur, nxt, p)
        if self._pallet_state.get(p) != "ending":
            return
        yield from self._enter_buffer(env, p, collector)
        # 这台让位后可能空出了线头/线上槽位：再试一次把缓冲里的本线台座排上来。
        if lid != "":
            self._stage_line_head(lid, env, collector)

    def _enter_buffer(self, env, p: str, collector: StatsCollector):
        """末端 → 返回轨缓冲：按米占位，满了就等；状态先记 `ending`。"""
        if self._pallet_state.get(p) == "buffered":
            return
        lid_stage = self._pallet_line.get(p, "")
        if lid_stage != "" and self._try_stage_returning(p, lid_stage, env, collector):
            # 富余/完工阶段：空台座直接回线头，不进共享缓冲。
            return
        key = str(self._pallet_parking.get(p, ""))
        space = self._pallet_buffer_space.get(key)
        if space is None:
            raise ModelConfigError(
                f"台座 {p!r} 找不到返回缓冲 {key!r}；"
                f"line_buffer 模式下每台台座都必须映射到 parking_<zone>")
        self._pallet_state[p] = "ending"
        lid = self._pallet_line.get(p, "")
        end = self._line_end_node.get(lid, "")
        if end != "":
            self._place_pallet_on_line(p, lid, end, env.now, collector, "ending")
        # 线尾等待的台座可以被等待起始位的梁**直接领走**
        # （见 `_claim_line_buffer_pallet` 的 ending 分支），所以进入 ending
        # 时要唤醒等待者；被领走后这里拿到缓冲位就原样退回。
        self._notify_pallet(env)
        amount = float(self._pallet_len.get(p, 0.0))
        yield space.get(amount)
        if self._pallet_state.get(p) != "ending":
            space.put(amount)
            return
        off = self._alloc_buffer_offset(key, amount)
        if off < 0.0:
            # 容器已批准容量，first-fit 理论上不应失败；退化为排在已占区间末尾，
            # 宁可超出一点也把位置记下来（不静默丢事件）。
            off = max((float(iv["end"]) for iv in
                       self._pallet_buffer_intervals.get(key, [])), default=0.0)
        self._pallet_offset[p] = {"key": key, "start": off, "end": off + amount}
        self._pallet_buffer_intervals.setdefault(key, []).append(
            {"start": off, "end": off + amount, "pallet": p})
        self._pallet_state[p] = "buffered"
        self._pallet_buffer.setdefault(key, []).append(p)
        self._emit_buffer_pos(p, key, off, env.now, collector)
        self._notify_pallet(env)
        # 刚进缓冲的台座如果本线已在整理阶段、且线上还有位置，立刻回线头。
        if lid_stage != "":
            self._stage_line_head(lid_stage, env, collector)

    def _alloc_buffer_offset(self, key: str, length: float) -> float:
        """在返回缓冲里找第一个放得下的空档；返回从入场端算起的米数。

        位置只用于回放；容量/时间仍由 `simpy.Container` 管。first-fit 保证
        多台 buffered 台座不重叠，且被领走留下的洞可以复用。
        """
        space = self._pallet_buffer_space.get(key)
        cap = float(space.capacity) if space is not None else 0.0
        cursor = 0.0
        for iv in sorted(self._pallet_buffer_intervals.get(key, []),
                         key=lambda x: float(x["start"])):
            if float(iv["start"]) - cursor >= length - 1e-9:
                break
            cursor = max(cursor, float(iv["end"]))
        if cap - cursor >= length - 1e-9:
            return cursor
        return -1.0

    def _free_buffer_offset(self, p: str) -> None:
        rec = self._pallet_offset.pop(p, None)
        if rec is None:
            return
        key = str(rec["key"])
        self._pallet_buffer_intervals[key] = [
            iv for iv in self._pallet_buffer_intervals.get(key, [])
            if str(iv["pallet"]) != p]

    def _emit_buffer_pos(self, p: str, key: str, offset_m: float, t: float,
                         collector: StatsCollector) -> None:
        node = self._mover_pos.get(p, "")
        track = self._track_of(p) if p in self.cfg.movers else ""
        # 带上车长：offset 是车头（区间起点），回放要把它换成车心。
        collector.on_mover_pos(p, node, t, track, "buffer", key, offset_m,
                               length_m=float(self._pallet_len.get(p, 0.0)))

    def _line_and_node_for_to(self, to_spec) -> tuple[str, str]:
        """目标位 → (所属产线, 命中节点)。多候选时取第一个能挂到产线上的。"""
        cands = [to_spec] if isinstance(to_spec, str) else list(to_spec or ())
        for n in cands:
            lid = self._station_line.get(str(n), "")
            if lid != "":
                return lid, str(n)
        return "", ""

    def _place_pallet_on_line(self, p: str, lid: str, node: str = "",
                              t: float = -1.0, collector: Optional[StatsCollector] = None,
                              reason: str = "") -> None:
        track = self._line_track.get(lid, "")
        pos = node or self._line_start_node.get(lid, "")
        if pos == "":
            if track != "":
                self._mover_track[p] = track
            return
        if collector is not None and t >= 0.0:
            self._set_mover_pos(p, pos, t, collector, reason, track)
            return
        if track != "":
            self._mover_track[p] = track
        self._mover_pos[p] = pos

    def _buffered_pallet_ok(self, lid: str, pallet: str) -> bool:
        """这台台座是否适配目标线：梁长必须一致；再要求同池/同线规格。

        只看梁长会让 30m 箱梁线和 30m T 梁线互换台座（回放里看着"台座跑错线"）。
        同工区同规格共享是允许的（池键相同或 home 线梁长/截面一致）。
        """
        ln = self.cfg.lines.get(lid)
        if ln is None:
            return True
        need = float(ln.length_m)
        got = float(self._pallet_len.get(pallet, 0.0))
        if need > 0.0 and got > 0.0 and abs(got - need) > 1e-6:
            return False
        pool = self.cfg.mover_pools.get(ln.pallet_pool, ())
        if pallet in pool:
            return True
        home_lid = self._pallet_line.get(pallet, "")
        if home_lid == lid or home_lid == "":
            return True
        home = self.cfg.lines.get(home_lid)
        if home is None:
            return True
        hs = str(home.section).strip()
        ls = str(ln.section).strip()
        if hs != "" and ls != "" and hs != ls:
            return False
        return True

    def _ending_pallet_for(self, lid: str) -> str:
        """本线/同规格、在线尾等缓冲的台座。直接领走它，绕过满缓冲。"""
        for p, st in self._pallet_state.items():
            if st != "ending" or str(p) not in self.cfg.movers:
                continue
            if self._buffered_pallet_ok(lid, str(p)):
                return str(p)
        return ""

    def _tail_ahead_for(self, lid: str) -> str:
        """本线末端（最后一个槽位）的空 ahead 台座。

        末端台座已经无路可走；有梁在等台座时，应该让它进返回缓冲，
        而不是等后面有人来推 —— 否则会出现"梁缺台座、台座却空着等"。
        """
        slots = self._line_slots.get(lid, [])
        if not slots:
            return ""
        last = len(slots) - 1
        for p, st in self._pallet_state.items():
            ps = str(p)
            if st != "ahead" or ps in self._tail_advancing:
                continue
            if ps not in self.cfg.movers:
                continue
            if not self._buffered_pallet_ok(lid, ps):
                continue
            idx = self._slot_index(lid, self._mover_pos.get(ps, ""))
            if idx != last:
                continue
            # 末端槽位已被别的移动预留时不抢；等下一次 _pallet_changed 再看。
            if self._slot_reserved.get((lid, idx), "") not in ("", ps):
                continue
            return ps
        return ""

    def _advance_tail_pallet(self, env, lid: str, p: str,
                             collector: Optional[StatsCollector] = None):
        """把末端 ahead 台座送进返回缓冲（0h 前进）；失败/被领走都收尾。"""
        try:
            yield from self._advance_empty(env, p, collector)
        finally:
            self._tail_advancing.discard(p)

    def _claim_line_buffer_pallet(self, env, lid: str, target: str = "",
                                  collector: Optional[StatsCollector] = None):
        """新梁领台座：本线起始位 → 同工区返回缓冲 FIFO → 等。

        **不碰 `ahead`**，也不跨线直接抢线上台座。
        """
        ln = self.cfg.lines.get(lid)
        key = self._parking_key_for_zone(ln.zone if ln is not None else "")
        while True:
            p = self._pallet_at_start.get(lid, "")
            if p != "" and self._pallet_state.get(p) == "start_idle":
                self._pallet_state[p] = "in_use"
                self._pallet_at_start[lid] = ""
                self._notify_pallet(env)
                return p
            q = self._pallet_buffer.get(key)
            if q is None:
                # 单缓冲时兜底；多区由 _validate_parking 保证不会走到这里。
                if len(self._pallet_buffer) == 1:
                    key = next(iter(self._pallet_buffer))
                    q = self._pallet_buffer[key]
                else:
                    q = []
            if q:
                # 同区缓冲是**多规格共用的**：优先挑与目标线同池/同规格的。
                pick = -1
                for i in range(len(q)):
                    if self._buffered_pallet_ok(lid, str(q[i])):
                        pick = i
                        break
                if pick < 0:
                    # 缓冲里没有本线能用的，但线尾可能正有本线台座在等缓冲位
                    # （缓冲被别的规格占满）。直接把它领到起始位，绕过满缓冲。
                    end_p = self._ending_pallet_for(lid)
                    if end_p != "":
                        self._pallet_state[end_p] = "in_use"
                        # 先不落位：form 位置可能还被上一片梁占着。位置由
                        # `pallet_to_form` 的 0h 腿在拿到 form 资源之后再落。
                        self._notify_pallet(env)
                        return end_p
                    # 本线有自己台座就等它回缓冲；没有本地台座的线才允许用队头。
                    if not self._line_local_pallets.get(lid, []):
                        pick = 0
                if pick >= 0:
                    p = q.pop(pick)
                    space = self._pallet_buffer_space.get(key)
                    if space is not None:
                        space.put(float(self._pallet_len.get(p, 0.0)))
                    self._free_buffer_offset(p)
                    self._pallet_state[p] = "in_use"
                    # 先不落位；等 form 资源拿到后由 0h 腿落位。
                    self._notify_pallet(env)
                    return p
            else:
                # 缓冲空：线尾有本线/同规格台座就直接用。
                end_p2 = self._ending_pallet_for(lid)
                if end_p2 != "":
                    self._pallet_state[end_p2] = "in_use"
                    # 先不落位；等 form 资源拿到后由 0h 腿落位。
                    self._notify_pallet(env)
                    return end_p2
            # 末端还有空 ahead 台座：有梁在等，就把它送进返回缓冲，
            # 走"末端 → 返回线 → 线头"，而不是等后面有人推它。
            p_tail = self._tail_ahead_for(lid)
            if p_tail != "":
                self._tail_advancing.add(p_tail)
                env.process(self._advance_tail_pallet(env, lid, p_tail, collector))
            yield self._pallet_changed

    def _notify_pallet(self, env) -> None:
        ev = self._pallet_changed
        if ev is not None and not ev.triggered:
            ev.succeed()
        self._pallet_changed = env.event()

    def _pallet_ready(self, mover: str) -> bool:
        """这台台座此刻能不能被派工。没有停车建模的台座恒为 true（旧模型）。"""
        if mover not in self._pallet_state:
            return True
        return self._pallet_state.get(mover) == "parked"

    def _relocate_empty_pallet(self, mover: str, to_spec, t: float,
                               collector: StatsCollector) -> None:
        """把空台座的**运行时轨道**切到目标线；**不挪位置**。

        目标位通常是一组模板位；`pallet_to_form` 的 form 资源可能还被上一片梁
        占着。位置必须等 form 资源拿到后、由 0h 腿再落，否则台座会提前压在
        模板位上（002 拆模、003 等模板班组时两个资源叠在 form4）。
        这里只改 `_mover_track` / `_pallet_line`，不动 `cfg.movers[...].track`。
        """
        cands = ([str(to_spec)] if isinstance(to_spec, str)
                 else [str(x) for x in (to_spec or ())])
        if not cands:
            return
        # 跨线/同区借来的空台座，从此按**目标线**的槽位向前回收；
        # 否则它卸梁后会按 home 线的槽位找位置（xx 实测会走错线）。
        lid_to, _node = self._line_and_node_for_to(cands)
        if lid_to != "":
            self._pallet_line[mover] = lid_to
        fallback = None
        for tid, td in self.cfg.tracks.items():
            hits = [n for n in cands if n in td.positions]
            if not hits:
                continue
            if td.kind == "ring":
                self._mover_track[mover] = tid
                return
            if fallback is None:
                fallback = tid
        if fallback is not None:
            self._mover_track[mover] = fallback

    def _claim_pallet(self, mover: str, env) -> None:
        """从停车区领走一台台座（车位在代理进程里释放，这里是纯状态切换）。"""
        if mover not in self._pallet_state:
            return
        self._pallet_state[mover] = "claimed"
        ev = self._pallet_claim_ev.get(mover)
        if ev is not None and not ev.triggered:
            ev.succeed()

    def _return_pallet(self, mover: str, env,
                       collector: StatsCollector) -> None:
        """台座卸完梁回场。"""
        if mover not in self._pallet_state:
            return
        if self._line_buffer_mode:
            # 线上循环：卸梁后只能向前到末端，再进返回缓冲；不倒退。
            # 逐格前进：下一格有人就先让那台往前腾（0h），没有就原地等。
            if self._pallet_state.get(mover) == "buffered":
                return
            env.process(self._advance_empty(env, mover, collector))
            return
        self._pallet_state[mover] = "returning"
        ev = self._pallet_return_ev.get(mover)
        if ev is not None and not ev.triggered:
            ev.succeed()

    # ------------------------------------------------------------------
    # 单梁进程
    # ------------------------------------------------------------------
    def _beam_flow(self, env, item: BeamItem, resources, collector: StatsCollector):
        beam = item.beam_id
        debug = self.cfg.scenario.debug
        if item.release_time > 0:
            yield env.timeout(item.release_time)

        route = self.cfg.routes[item.beam_type]
        if not self.cfg.scenario.truck_out:
            # 不装车：梁留在存梁区，跳过"等待架梁"与"装车"，存梁位永不释放
            route = tuple(st for st in route if st.name not in ("load", "wait_install"))

        held: dict[str, object] = {}   # 资源键 -> request 句柄
        # 运行时绑定给本梁的实体（move.bind 挑中的台座与池槽 / move.occupy 占住的存梁位）：
        # 名字运行时才知道，配置里写不出来，由某个 release_bound 的步骤统一释放。
        # 故意**不放** held —— held 里的键参与"只向更高锁序请求"的断言，
        # 而移动体/池/存梁位都是锁序最靠后的，放进去会把后面所有 acquire 都卡死。
        # 独占性仍由 simpy 资源本身保证（句柄一直握在手里）。
        bound: dict[str, object] = {}
        produce_time: Optional[float] = None
        t_end = 0.0
        # 产成口径：有显式 `produces` 的路线按字段走；老配置没有该字段时
        # 继续用步名 "move" 兜底（M02）。不能在两种口径之间逐帧混用。
        has_produces = any(st.produces for st in route)

        for step in route:
            if step.parallel:
                _t_fork, t_end = yield from self._run_parallel(
                    env, item, step, resources, collector, held, bound)
            elif step.move:
                _t_start, t_end = yield from self._exec_move(
                    env, item, step, resources, collector, held, bound)
            else:
                _t_start, t_end = yield from self._exec_step(
                    env, item, step, resources, collector, held, bound)
            if step.produces or (not has_produces and step.name == "move"):
                produce_time = t_end

        # 兜底：路线走完仍握着的运行时绑定（配置漏了 release_* 步骤）在这里还掉，
        # 否则监控里会留下一条永不闭合的占用。
        for k in sorted(bound):
            resources[k].release(bound.pop(k))
            collector.on_release(k, beam, env.now)
            if k in self._pallet_state:
                self._return_pallet(k, env, collector)

        ship_time = t_end if route else (produce_time or 0.0)
        if produce_time is None:
            produce_time = ship_time
        collector.on_beam_done(beam, produce_time, ship_time)
        self._note_beam_done(item, env, collector)

    # ------------------------------------------------------------------
    # 单步执行体（主路线与并行子路线共用；资源状态经 held 进出）
    # ------------------------------------------------------------------
    def _exec_step(self, env, item: BeamItem, step, resources, collector, held, bound):
        """执行一个普通工序步，返回 (t_start, t_end)。与旧 _beam_flow 循环体语义一致。"""
        beam = item.beam_id
        debug = self.cfg.scenario.debug
        idx = self._idx
        t_start = env.now
        # 0) wait_free：等待目标资源空闲（不占用，探针 request 拿到即释放；不记监控）
        if step.wait_free:
            tgt = resources[step.wait_free]
            while tgt.count >= tgt.capacity:
                probe = tgt.request()
                yield probe
                tgt.release(probe)  # 拿到即释放：只是探测"此刻空闲"，不算占用
            collector.on_step(beam, step.name, t_start, env.now)
            return t_start, env.now
        # 0.5) release_bound：释放本梁运行时绑定的实体（bind 的台座 / occupy 的存梁位）。
        # 必须发生在任何 acquire 之前 —— 这些键在锁序里靠后，留着会挡住后面的获取
        # （例如 place_storage 要 acquire storage，而台座的锁序更高）。
        # 按类型释放：release_bound 只管移动体（含池槽），release_slot 只管目标位资源；
        # release_slots 只放名单里的那几个 —— 台座从 form4 开到 cure4 后只该放 form4，
        # 不能把刚占上的 cure4 一起放掉（否则 003 还在 form4 等 cure 时，004 就压上来了）。
        if step.release_slots:
            for k in step.release_slots:
                req = bound.pop(k, None)
                if req is None:
                    continue
                resources[k].release(req)
                collector.on_release(k, beam, env.now)
        if step.release_bound or step.release_slot:
            for k in sorted(bound):
                is_moverish = k in self.cfg.movers or k in self.cfg.mover_pools
                if (is_moverish and step.release_bound) or (not is_moverish and step.release_slot):
                    resources[k].release(bound.pop(k))
                    collector.on_release(k, beam, env.now)
                    if is_moverish and step.release_bound:
                        # 台座卸完梁才回停车区；从这里起它可以被别的梁领走。
                        self._return_pallet(k, env, collector)
        # 1) release_at="start"：本步获取前先释放
        if step.release_at == "start":
            for k in step.release:
                if debug:
                    assert k in held, f"[{beam}] {step.name}: release {k} 但未持有"
                req = held.pop(k)
                resources[k].release(req)
                collector.on_release(k, beam, env.now)

        # 2) 请求缺失资源（严格全局锁序递增）
        to_acquire = [k for k in step.acquire if k not in held]
        max_held_idx = max((idx[k] for k in held), default=-1)
        to_acquire.sort(key=lambda k: idx[k])
        for k in to_acquire:
            if debug:
                assert idx[k] > max_held_idx, (
                    f"[{beam}] {step.name}: 请求锁序 {idx[k]} 的资源 {k}，"
                    f"但已持有最大锁序 {max_held_idx} —— 无环保证被破坏")
            collector.on_wait_start(k, beam, step.name, env.now)
            req = self._req(resources, k, item)
            yield req
            collector.on_acquire(k, beam, env.now)
            held[k] = req

        # 2.4) 多产出物：本步产出新的 Load（如绑扎产出顶板骨架）。
        #      必须在 `at` 之前创建，`at` 才能把**这个产出物**放到工位上；
        #      主梁 load（id=梁号）从 t=0 就存在，不在 produces_loads 里。
        for key in step.produces_loads:
            lid = self._load_id(beam, key)
            if lid in self._loads:
                raise ModelConfigError(
                    f"[{beam}] {step.name}: 产出物 {key!r} 已经存在"
                    f"（load={lid}），不能重复创建")
            self._loads[lid] = Load(id=lid, kind=key, since=env.now)
            collector.on_load_created(lid, key, env.now)

        # 2.5) at：**拿到资源之后**才把荷载放到声明的那个节点上（`Load` 的第三处写入口）。
        #      `at` 陈述的是"真的开工了，骨架在胎架上" —— 排队等胎架的梁还没开工：
        #      胎架容量 1、别人正占着，它的骨架不可能正在那张胎架上。
        #      曾经这句写在函数最开头（请求资源之前），于是 t=0 时 8 片梁的
        #      `Load.node` 全变成 `jigs`、而只有 001 拿着 jig 资源 —— 引擎自己两本账
        #      就先打架了；回放一旦改读 `Load.node`，会把 8 片梁一起画到胎架上。
        #      时刻取 `env.now`（真拿到资源那一刻），不是 `t_start`（含排队的请求时刻），
        #      否则事件流会把"等了 135h 才轮到我"写成"我从 t=0 就在胎架上"。
        if step.at:
            at_lid = self._load_id(beam, step.load)
            ld = self._loads.get(at_lid)
            if ld is None:
                raise ModelConfigError(
                    f"[{beam}] {step.name}: at 指向的产出物 {step.load!r} 不存在"
                    f"（load={at_lid}）—— 先在本步或上游 produces_loads 里创建")
            # 已经在载体上时，`_mark_load_at` 只核对载体位置，不占位置账；
            # 没上车才需要等目标位置空出来。
            if ld.carrier is None:
                yield from self._place_acquire(env, at_lid, step.at)
            self._mark_load_at(at_lid, step.at, env.now, collector)

        # 3) 工序节拍（wait_until="install"：等待到该梁架梁时刻，install_h 缺省视为 0）
        if step.wait_until == "install":
            target = item.install_h if item.install_h is not None else 0.0
            dur = max(0.0, target - env.now)
        else:
            dur = sample_duration(step.process_time, self.rng)
        yield env.timeout(dur)
        t_end = env.now

        # 3b) release_at="end"：作业完成后释放（默认，物理自然语义）
        if step.release_at == "end":
            for k in step.release:
                req = held.pop(k)
                resources[k].release(req)
                collector.on_release(k, beam, t_end)

        # 4) 本步新获取但未 hold 的资源立即释放
        for k in to_acquire:
            if k in step.hold:
                continue
            if k in held:
                req = held.pop(k)
                resources[k].release(req)
                collector.on_release(k, beam, t_end)

        # 4.5) 多产出物：本步结束时移除被消耗的产出物（如入模后骨架并入梁体）。
        for key in step.consumes_loads:
            lid = self._load_id(beam, key)
            ld = self._loads.get(lid)
            if ld is None:
                raise ModelConfigError(
                    f"[{beam}] {step.name}: 要消耗的产出物 {key!r} 不存在"
                    f"（load={lid}）")
            if ld.carrier is not None:
                raise ModelConfigError(
                    f"[{beam}] {step.name}: 产出物 {key!r} 还在 {ld.carrier} 上，"
                    f"不能在本步消耗；先卸下再装配")
            if ld.node is not None:
                self._place_release(lid, ld.node)
            del self._loads[lid]
            collector.on_load_consumed(lid, ld.kind, t_end)

        collector.on_step(beam, step.name, t_start, t_end)
        return t_start, t_end

    # ------------------------------------------------------------------
    # 并行子工序（fork/join）
    # ------------------------------------------------------------------
    def _run_sub_route(self, env, item, route, sub_name, resources, collector):
        """执行一条并行子路线：独立 held（空开始）。

        结束时仍持有的资源**交回主路线**（join 后主路线继续持有，直到 release）；
        绑定的移动体暂不支持交回（主路线的 bound 账本不知道它）。
        """
        held: dict[str, object] = {}
        bound: dict[str, object] = {}
        for step in route:
            if step.move:
                yield from self._exec_move(env, item, step, resources, collector, held, bound)
            else:
                yield from self._exec_step(env, item, step, resources, collector, held, bound)
        # 绑定实体可以交回主路线（C2 的台座/模板位交接）；是否允许由
        # `_run_parallel` 按 hand_off_bound 判断，这里只把账带回去。
        return env.now, held, bound

    def _run_parallel(self, env, item, step, resources, collector, held, bound):
        """fork/join：同时启动各子路线进程，全部完成后合拢返回 (t_fork, t_join)。

        子路线结束交回的 held 资源并入主路线；`step.hand_off` 必须与
        各分支实际交回的集合完全一致（静态校验同口径）。
        """
        beam = item.beam_id
        if held or bound:  # 静态校验已保证主路线到此为空；运行期兜底
            raise ModelConfigError(
                f"[{beam}] {step.name}: 并行步进入时仍持有资源 "
                f"{sorted(set(held) | set(bound))}")
        t_fork = env.now
        sub_map = self.cfg.parallel[item.beam_type]
        procs = [
            env.process(self._run_sub_route(env, item, sub_map[n], n, resources, collector))
            for n in step.parallel
        ]
        # join：任一子进程失败 → simpy 4.1.2 AllOf 自动上抛该异常
        yield simpy.events.AllOf(env, procs)
        t_join = env.now
        got: dict[str, object] = {}
        got_bound: dict[str, object] = {}
        for proc in procs:
            _t_sub, sub_held, sub_bound = proc.value
            for k, req in sub_held.items():
                if k in got:
                    raise ModelConfigError(
                        f"[{beam}] {step.name}: 两个分支都交回资源 {k}；"
                        f"同一资源不能被两个分支同时 hold")
                got[k] = req
            for k, req in sub_bound.items():
                if k in got_bound:
                    raise ModelConfigError(
                        f"[{beam}] {step.name}: 两个分支都交回绑定实体 {k}")
                if not self._bound_allowed(k, set(step.hand_off_bound)):
                    raise ModelConfigError(
                        f"[{beam}] {step.name}: 分支交回绑定实体 {k}，"
                        f"但 hand_off_bound={sorted(step.hand_off_bound)} 没声明它"
                        f"（成员名可借其池名声明）")
                got_bound[k] = req
        want = set(step.hand_off)
        if set(got) != want:
            raise ModelConfigError(
                f"[{beam}] {step.name}: 分支交回 {sorted(got)}，"
                f"但 hand_off={sorted(want)}；两边必须一致")
        want_bound = set(step.hand_off_bound)
        # 池名是"允许该池成员交回"的声明，不一定是 bound 里的句柄：
        # line_buffer 领台座走 `_claim_line_buffer_pallet`，根本不占池槽。
        missing_bound = [k for k in self._required_bound(want_bound)
                         if k not in got_bound]
        if missing_bound:
            raise ModelConfigError(
                f"[{beam}] {step.name}: hand_off_bound={sorted(want_bound)}，"
                f"缺少 {missing_bound}（实际交回 {sorted(got_bound)}）")
        held.update(got)
        bound.update(got_bound)
        # 并行步自身不产生占用、不记 StepRecord（子条形即该阶段的可视表达）
        return t_fork, t_join

    # ------------------------------------------------------------------
    # 轨道移动（move 步）
    # ------------------------------------------------------------------
    def _route_edges(self, mover: str, to: str) -> list:
        """从移动体当前位走到 to 的段序列 [(a, b, 米), ...]；start==to 返回 []。

        - `ring`：**单向绕圈**（固定沿 positions 前向走，至多一圈，会绕回起点那条闭环边）。
          跑道型循环流水线的语义就是单向，不能抄近路往回。
        - `path`：**直线轨，可往返** —— 目标在右边就向右走、在左边就向左走，
          走到端点为止（没有闭环边）。龙门吊轨就是这种。
        """
        mv = self.cfg.movers[mover]
        td = self.cfg.tracks[self._track_of(mover)]
        positions = td.positions
        cur = self._mover_pos[mover]
        i, j = positions.index(cur), positions.index(to)
        if i == j:
            return []
        if td.kind == "path":
            if i < j:   # 向右
                return [(positions[k], positions[k + 1],
                         float(td.edges[f"{positions[k]}-{positions[k + 1]}"]))
                        for k in range(i, j)]
            return [(positions[k], positions[k - 1],   # 向左
                     float(td.edges[f"{positions[k - 1]}-{positions[k]}"]))
                    for k in range(i, j, -1)]
        out, n = [], len(positions)
        while i != j:
            b = positions[(i + 1) % n]
            key = f"{positions[i]}-{b}"
            out.append((positions[i], b, float(td.edges[key])))
            i = (i + 1) % n
        return out

    def _pick_candidates(self, mv_name: str, to_spec) -> list:
        """本步的**有序候选位**。数组时只保留本车所在轨道上的
        （多线各自成环时，"只在本环上挑"这一条就挡住了跨线）。"""
        if isinstance(to_spec, str):
            return [to_spec]
        var_on_track = self.cfg.tracks[self._track_of(mv_name)].positions
        return [str(t) for t in to_spec if str(t) in var_on_track] \
            or [str(t) for t in to_spec]

    def _reserve_target(self, env, resources, collector, mv_name, to_spec, beam, step, item):
        """选目标位；要占位（`occupy`）就**现在把位置定下来**（满了就在这里等）。

        两件事：
        1. **互斥早拿、占用晚报**：排队拿到名额后只上报 `on_wait_served`（结束"等待"统计），
           真正的"占用"等搬到位那一刻由调用方 `on_acquire` —— 否则排队那几十小时会被
           算成"台座被占用"，回放里的格位也会提前亮。
        2. **多个候选位时"挑最先空出来的"**：同时向所有候选位发请求，**谁先被批准就用谁**，
           其余当场撤销（`env.any_of` 事件驱动，不是轮询）。
           为什么不能"全忙就死等第一个"：存梁位是靠装车腾出来的，而装车又要等龙门吊 ——
           谁先空其实算不准，猜错就会白等几百小时（实测 B32-008 因此白等 240 h）。
        返回 (目标位, 占位请求句柄)。
        """
        cand = self._pick_candidates(mv_name, to_spec)
        if not step.move.get("occupy"):
            # 不占位：取第一个空闲的，都忙就取第一个（不用排队，没有"等哪条队"的问题）
            for node in cand:
                r = resources.get(node)
                if r is None or r.count < r.capacity:
                    return node, None
            return cand[0], None

        if len(cand) == 1:
            node = cand[0]
            collector.on_wait_start(node, beam, step.name, env.now)
            rq = self._req(resources, node, item)
            yield rq
            collector.on_wait_served(node, beam, env.now)
            return node, rq

        # 多候选：同时排所有队，先到先得
        pending = []
        for node in cand:
            if node not in resources:
                continue
            collector.on_wait_start(node, beam, step.name, env.now)
            pending.append((node, resources[node], self._req(resources, node, item)))
        if not pending:
            return cand[0], None
        yield env.any_of([rq for _n, _r, rq in pending])
        # 同一刻可能被批准多个：只留一个，其余还回去；还没批的就撤销
        # （这段里没有 yield，别的梁插不进来，不会出现"同时占着两个位置"）
        chosen = None
        for node, res, rq in pending:
            if rq.triggered:
                if chosen is None:
                    chosen = (node, rq)
                else:
                    res.release(rq)
                    # 撤销的候选也要收口：否则 trace 里只有 wait_queued、没有结束事件，
                    # 回放会把这条候选永远当成"还在等"（旧版 UI 的假等待就是这么来的）。
                    collector.on_wait_cancel(node, beam, env.now)
            else:
                rq.cancel()
                collector.on_wait_cancel(node, beam, env.now)
        node, rq = chosen
        collector.on_wait_served(node, beam, env.now)
        return node, rq

    def _reserve_line_board_target(self, env, resources, collector, to_spec,
                                   beam, step, item):
        """`pallet_to_form`：**先占模板位，再领台座**。

        原来先领台座、后抢 form：form 还被上一片梁占着时，台座已经被放到
        form 上，回放里两个资源重叠。这里先等 form 空闲，台座保持原状态
        （线头/缓冲/线尾），拿到 form 后才领、再 0h 落位。
        """
        cands = ([to_spec] if isinstance(to_spec, str)
                 else [str(x) for x in (to_spec or ())])
        if not cands:
            return "", None
        if not bool(step.move.get("occupy")):
            return cands[0], None
        usable = [str(n) for n in cands if str(n) in resources]
        if not usable:
            return cands[0], None
        if len(usable) == 1:
            node = usable[0]
            collector.on_wait_start(node, beam, step.name, env.now)
            rq = self._req(resources, node, item)
            yield rq
            collector.on_wait_served(node, beam, env.now)
            return node, rq
        pending = []
        for node in usable:
            collector.on_wait_start(node, beam, step.name, env.now)
            pending.append((node, resources[node], self._req(resources, node, item)))
        yield env.any_of([rq for _n, _r, rq in pending])
        chosen = None
        for node, res, rq in pending:
            if rq.triggered:
                if chosen is None:
                    chosen = (node, rq)
                else:
                    res.release(rq)
                    # 撤销的候选也要收口：否则 trace 里只有 wait_queued、没有结束事件，
                    # 回放会把这条候选永远当成"还在等"（旧版 UI 的假等待就是这么来的）。
                    collector.on_wait_cancel(node, beam, env.now)
            else:
                rq.cancel()
                collector.on_wait_cancel(node, beam, env.now)
        node, rq = chosen
        collector.on_wait_served(node, beam, env.now)
        return node, rq

    def _exec_move(self, env, item, step, resources, collector, held, bound):
        """纯移动步：独占移动体 → 逐腿逐边占段走行 → 到位。

        带 from（取件点）：先"空驶"从移动体实际位置到 from，再到 to——
        空驶按实际当前位置实时算，多梁并发无需写死调度。
        无 from：单腿（当前位置→to），与旧语义逐字节等价。
        期间 held 一般不做增删（普通资源跨 move 自动延续），两个例外：

        - `bind=true`（mover 必须是池名）：登车时派工挑一台空闲台车并**绑定给本梁**
          （句柄进 held + bound），本梁后续 move 直接复用，不再重新派工、不再占池槽；
        - `to` 为数组：目标从候选位里挑一个**当前空闲**的（取第一个同名资源未占满的），
          `occupy=true` 时到站后占用该同名资源（cap-1）并进 held + bound。
        两者都由某个 `release_bound` 的普通步释放（名字运行时才知道，配置里写不出来）。

        段/移动体资源键见 full_capacity_registry；段键 = 轨道名:A-B。
        """
        beam = item.beam_id
        load_id = self._load_id(beam, step.load)
        if step.load and load_id not in self._loads:
            raise ModelConfigError(
                f"[{beam}] {step.name}: move.load 指向的产出物 {step.load!r} 不存在"
                f"（load={load_id}）—— 先在上游 produces_loads 里创建")
        pool_name = step.move["mover"]
        want_bind = bool(step.move.get("bind"))
        want_occupy = bool(step.move.get("occupy"))
        want_to_bound = bool(step.move.get("to_bound"))
        t_start = env.now
        # 目标位 `to_bound`：去**本梁绑定的那台车此刻所在**的节点。
        # 注意 `bound` 里那台车**不是**本步的 `mv_name` —— 吊运步里 mover 是龙门吊 g1，
        # 绑定的车是台车 p1："送到哪儿"取决于 p1 停在哪个模板位。两个移动体别搞混。
        # 解出来是个**单点节点名**，后面照 `to` 为字符串的既有分支走。
        if want_to_bound:
            binder = next((k for k in bound if k in self.cfg.movers), None)
            if binder is None:
                raise ModelConfigError(
                    f"[{beam}] {step.name}: move.to_bound 要求本梁已绑定一台移动体"
                    f"（前面得有个 bind 的步），此刻 bound={sorted(bound)} —— "
                    f"没有绑定就没有「送到哪」这回事")
            to_spec = self._mover_pos[binder]
        else:
            to_spec = step.move["to"]

        # ⓐ 选移动体：本梁已绑定的 → 直接复用；否则池派工；再否则就是具体移动体名
        pool = self.cfg.mover_pools.get(pool_name)
        req_pool = None
        mv_name: Optional[str] = None
        if pool is not None:
            for member in pool:
                if member in bound:
                    mv_name = member   # 全程沿用本梁登车时绑定的那台
                    break
            # line_buffer 的返回缓冲是同区共享的，领到的台座可能来自**另一个
            # 同规格池**（旧布局/规格键不同），此时它不在当前 pool 名单里。
            # 台座池的后续 move（pallet_to_cure）必须复用本梁已绑定的那台；
            # 否则会重新排队等一台"本池"台座，而本池台座也被别的梁绑着 ——
            # 实测 20 片梁时在这里永久卡死（watchdog）。
            # 龙门吊池不走这条：`hoist_cage` / `move` 的池名是 `gantry_*`，
            # bound 里那台是台座，绝不能拿来当吊车。
            if mv_name is None and bound:
                reuse_bound = (pool_name == "pallet"
                               or pool_name.startswith("pallet_")
                               or pool_name in bound)
                if reuse_bound:
                    for member in bound:
                        if member in self.cfg.movers:
                            mv_name = member
                            break
        # ⓐ' 目标位**能在取移动体之前**定下来的（单点名 / 非池 / 池里已绑定给本梁的那台车）
        #     → 先把位置占下来，再去取车搬梁："有地方放才去搬"。
        #     对龙门吊这是**必须**的：存梁位靠"装车"（`to_truck`）腾出来，而装车又要用龙门吊 ——
        #     若先独占龙门吊再排队等台座，就没人腾得出台座（死锁）。
        #     池要现派车时目标位依赖抽到的那台车，只能等派完车、出发前再占（见 ②）。
        # `pallet_to_form`：**先等模板位空闲，再领台座**。
        # 否则 form 还被上一片梁占着时，领到的台座会提前压在模板位上，
        # 回放里就是"002 拆模、003 等模板班组，两个资源叠在 form4"。
        board_pre = (self._line_buffer_mode and pool is not None and want_bind
                     and bool(step.move.get("empty_by_gantry")))
        board_to = ""
        board_occ = None
        if board_pre:
            board_to, board_occ = yield from self._reserve_line_board_target(
                env, resources, collector, to_spec, beam, step, item)

        occ_rq = None
        to = ""
        if board_pre:
            to, occ_rq = board_to, board_occ
        claimed_transient = False

        # 线上循环模型：pallet_to_form（`empty_by_gantry`）从「本线起始位 → 返回缓冲」
        # 领台座，不再从池里所有台座随便挑，也不碰前方空闲台座。
        # 只认 `empty_by_gantry`，不能按"任何 bind 的池移动"拦截 —— 龙门吊的
        # bind/from_bound 也会走这里，误拦会把台座当成吊车派出去。
        if (mv_name is None and self._line_buffer_mode
                and pool is not None and want_bind
                and bool(step.move.get("empty_by_gantry"))):
            lid, target = self._line_and_node_for_to(to_spec)
            if lid != "":
                # 回放要能看见"在等台座"：line_buffer 领台座不走池 _req，
                # 不在这里补 wait 事件，画面上就是梁绑扎完了却一动不动。
                wait_res = pool_name if pool_name != "" else "line_buffer:" + lid
                collector.on_wait_start(wait_res, beam, step.name, env.now)
                mv_name = yield from self._claim_line_buffer_pallet(
                    env, lid, target, collector)
                collector.on_wait_served(wait_res, beam, env.now)
            else:
                raise ModelConfigError(
                    f"[{beam}] {step.name}: 找不到目标产线（to={to_spec!r}）")

        if mv_name is None and pool is not None:
            # 池派工：先占池容量槽排队（fcfs/edd 派工作用于池上），再挑一台空闲台车。
            # 停车区模式下"空闲"还不够 —— 台座必须**已经停在停车位**才可被领用；
            # 全在回场路上/等车位时，这里等一个"停车区变了"的事件，而不是死等某台车。
            collector.on_wait_start(pool_name, beam, step.name, env.now)
            req_pool = self._req(resources, pool_name, item)
            yield req_pool
            collector.on_acquire(pool_name, beam, env.now)
            pickup0 = step.move.get("from")
            while mv_name is None:
                if pickup0 is None:
                    # 无取件点：任取第一台空闲车
                    for member in pool:
                        if resources[member].count == 0 and self._pallet_ready(member):
                            mv_name = member
                            break
                else:
                    # 有取件点：选空驶回位最短者；平局则选累计走行最少者（均衡负载）
                    best_dist = float("inf")
                    best_member: Optional[str] = None
                    pickup_nodes = ([pickup0] if isinstance(pickup0, str)
                                    else [str(x) for x in pickup0])
                    for member in pool:
                        if resources[member].count != 0 or not self._pallet_ready(member):
                            continue
                        # 该车的运行时轨道上至少有一个取件点，否则算不了空驶
                        mpos = self.cfg.tracks[self._track_of(member)].positions
                        if not any(p in mpos for p in pickup_nodes):
                            continue
                        # 每台车按**自己轨道上**的取件点算空驶（多线各自成环时才有意义）
                        dist = self._deadhead_len(member, self._pickup_node(member, pickup0))
                        if best_member is None or dist < best_dist - 1e-9:
                            best_dist = dist
                            best_member = member
                        elif abs(dist - best_dist) < 1e-9:
                            cnt_cur = self._mover_stats.get(member, [0, 0, 0])[0]
                            cnt_best = self._mover_stats.get(best_member, [0, 0, 0])[0]
                            if cnt_cur < cnt_best:
                                best_member = member
                    mv_name = best_member
                if mv_name is not None:
                    break
                # 有停车建模的池：等"某台台座停进了停车区/被领走"；没有就维持旧错误。
                if not any(m in self._pallet_state for m in pool):
                    raise ModelConfigError(
                        f"移动体池 {pool_name} 无空闲台车（池容量与成员数不一致）")
                yield self._pallet_changed
            # 领走：占用停车位的那台台座让出车位，进入"在用"。
            # 不 bind 的临时行程到站就还车（见本函数末尾）。
            self._claim_pallet(str(mv_name), env)
            if not want_bind:
                claimed_transient = True
        elif mv_name is None:
            mv_name = pool_name

        # 同规格台座跨线：空台座由龙门吊 0h 搬到**本片梁那条线**的模板位。
        # 运行时把它的轨道也改过去；否则 `_pick_candidates` 会拿旧线的站去过滤。
        if want_bind and bool(step.move.get("empty_by_gantry")):
            self._relocate_empty_pallet(str(mv_name), to_spec, env.now, collector)

        # ⓐ' 运行时轨道闸门：`to_bound` 的目标位**静态查不出来**（要去问那台车此刻在哪），
        #     所以只能在这里兜底 —— 口径与 `_load_pickup` 一致：解出来的节点必须在本移动体
        #     的轨道上，否则是配置/拓扑错误（如台车停在一个龙门吊轨上没有的工位）。
        #     不报的话 `_route_edges` 会抛 `ValueError: 'X' is not in list`，看不出病根。
        track_now = self._track_of(mv_name)
        if want_to_bound and to_spec not in self.cfg.tracks[track_now].positions:
            raise ModelConfigError(
                f"[{beam}] {step.name}: to_bound 解到 {to_spec!r}，"
                f"不在移动体 {mv_name} 的轨道 {track_now} 上 "
                f"{list(self.cfg.tracks[track_now].positions)} —— "
                f"绑定的那台车停在移动体到不了的地方（配置/拓扑有错）")

        # ⓐ'' 移动体定了（单点名 / 非池 / 池里已绑定给本梁的那台车）→ 目标位可以现在就选。
        #     **先把位置占下来，再去独占移动体** —— "有地方放才去搬"。
        #     顺序不能反：存梁位靠"装车"（`to_truck`）腾出来，而装车又要用龙门吊；
        #     若先独占龙门吊再排队等台座，四个台座全被等装车的梁占着、龙门吊又被等台座的梁
        #     占着，谁也动不了（实测就是这么死锁的）。
        if (not board_pre
                and (isinstance(to_spec, str) or pool is None or mv_name in bound)):
            to, occ_rq = yield from self._reserve_target(
                env, resources, collector, mv_name, to_spec, beam, step, item)

        # ① 独占移动体（**先取后规划**，保证按"拿到的实际位置"算空驶）。
        #    已绑定的那台句柄在 bound 里：不再请求，也不在本步末尾释放。
        keep_mover = mv_name in bound
        req_m = None
        if not keep_mover:
            collector.on_wait_start(mv_name, beam, step.name, env.now)
            req_m = self._req(resources, mv_name, item)
            yield req_m
            # 占用报告**必须留在这里**：回放的 `_build_mover_segs` 靠"移动体占用区间"
            # 把行程段归到正确的移动体上；报晚了这些段会失去归属、被算到别的移动体头上。
            # 至于"空车那趟不该上梁的颜色"，由腿上的 **`dh` 字段**解决（v3 起是显式字段，
            # 原来是 `@空驶` 名字后缀 —— 见 godot/TODO.md 第 13 条第 2 步）。
            collector.on_acquire(mv_name, beam, env.now)
        if want_bind and not keep_mover:
            # 绑定：台车与池槽都记进 bound（池槽是"我占着一台"的令牌，保持一致才好让
            # 后来的梁在池上排队），到 release_bound 时一起还。
            bound[mv_name] = req_m
            req_m = None
            keep_mover = True
            if req_pool is not None:
                bound[pool_name] = req_pool
                req_pool = None

        # ② 目标：上面能提前定的（单点名 / 非池 / 已绑定那台车）在 ⓐ' 就定了；
        #    这里补"池要现派车"的情形 —— 候选位要按**抽到的那台车**所在轨道过滤，
        #    只能到这时才知道去哪儿。占位也从这里开始（**出发之前**，而不是走完之后）。
        if to == "":
            to, occ_rq = yield from self._reserve_target(
                env, resources, collector, mv_name, to_spec, beam, step, item)

        # ③ 规划腿：**拿到移动体之后**才读它的实际位置（先取后规划 —— 并发时
        #    另一片梁可能正占着它，"读早了"会算出错误的空驶距离）。
        origin = self._mover_pos[mv_name]
        if step.move.get("from_bound"):
            # 取件点 = **荷载此刻在哪**（查表，不再扫 bound/held 反推）。
            # 卸梁那步荷载在台车上（carrier=p1）；装车那步荷载在存梁位上（node=sto1）
            # —— 同一个开关、同一套解析，不必为每种"从 A 吊到 B"各写一条规则。
            # 与"载体是台车还是别的"无关 —— 荷载记着自己在哪，这里只查表。
            pickup = self._load_pickup(mv_name, load_id) or origin
        elif "from" in step.move:
            pickup = self._pickup_node(mv_name, step.move["from"])
        else:
            pickup = origin
        has_deadhead = pickup != origin
        # 腿：空驶（车去取件，车上没东西）/ 载运（带着荷载走）。
        #  · 有取件点：先去取件的空驶腿 + 载梁腿
        #  · bind 且无取件点（如 pallet_to_form）：这一趟**就是空车开过去接骨架**，
        #    梁此刻还在胎架上、要到站才上车 —— 所以也是空驶腿（荷载归 None）
        legs: list[Leg] = []
        if has_deadhead:
            legs.append(Leg(to=pickup, kind=LEG_DEADHEAD))
            legs.append(Leg(to=to, kind=LEG_LADEN, load=load_id))
        elif want_bind:
            legs.append(Leg(to=to, kind=LEG_DEADHEAD))
        else:
            legs.append(Leg(to=to, kind=LEG_LADEN, load=load_id))

        # ③ 逐腿逐边：req 段 → timeout(边长/速度) → release
        mv = self.cfg.movers[mv_name]
        speed_h = mv.speed * 3600.0  # 米/小时
        # 空台座由龙门吊搬到停车区/模板位：**0 时长、不占轨道段**（用户 2026-11-29 定的简化）。
        # 只作用于空驶腿；载着梁的腿照旧按距离/速度计时。
        zero_empty = bool(step.move.get("empty_by_gantry"))
        for leg in legs:
            # 腿名报**裸步名**，"空不空"由 `dh` 这个**字段**说 —— 不再把物理事实编码进
            # 字符串、再让回放 `contains("@")` 解析回来（godot/TODO.md 第 13 条第 2 步）。
            dh = leg.kind == LEG_DEADHEAD
            # 线上单轨：这条腿要走过的槽位（from, to]，先让空台座腾开再走，
            # 并把整段路径预留住，免得走行途中又被别的空台座塞回来。
            move_lid = ""
            move_lo = move_hi = -1
            if str(mv_name) in self._pallet_line:
                target_lid = self._station_line.get(str(leg.to), "")
                if target_lid != "":
                    cur_node = self._mover_pos.get(mv_name, "")
                    fi = self._slot_index(target_lid, cur_node)
                    ti = self._slot_index(target_lid, str(leg.to))
                    if ti >= 0:
                        lo = fi if fi >= 0 else ti - 1
                        if ti > lo:
                            yield from self._clear_range(
                                env, target_lid, lo, ti, str(mv_name), collector)
                            move_lid, move_lo, move_hi = target_lid, lo, ti
            if zero_empty and dh:
                t_leg = env.now
                self._set_mover_pos(mv_name, leg.to, env.now, collector, "empty_gantry")
                if move_lid:
                    self._release_range(move_lid, move_lo, move_hi, str(mv_name))
                collector.on_step(beam, step.name, t_leg, env.now, dh=True)
                continue
            # 载运腿开头 = **挂钩/上车那一刻**（取件点）。已在车上（如台车从模板位
            # 一路开到养护棚：荷载一直在 p1 上）就不再重复挂。
            ld = self._loads.get(leg.load) if leg.load else None
            if ld is not None and ld.carrier != mv_name:
                self._attach(ld, mv_name, env.now, collector)
            t_leg = env.now
            leg_edges = self._route_edges(mv_name, leg.to)
            for a, b, length_m in leg_edges:
                ek = self.cfg.segment_key(self._track_of(mv_name), a, b)
                collector.on_wait_start(ek, beam, step.name, env.now, dh=dh)
                rq = self._req(resources, ek, item)
                yield rq
                # 段键与方向无关（同一物理段两向互斥），所以**实际走行方向**（a→b）、
                # **腿名**、**是不是空驶腿**、**哪台车在走**一并报上去 —— 回放据此直接画，
                # 不必再反推。（最后这项是"一片梁同时只占一台移动体"这个反推失效后才补的：
                # `bind` 的台车长期占着本梁，龙门吊吊运又临时占一台，龙门吊一放，
                # 台车那段行程就被反推表抹掉了 —— 见 monitor.OccRecord.mover。）
                collector.on_acquire(ek, beam, env.now, step=step.name, frm=a, to=b, dh=dh,
                                     mover=mv_name)
                yield env.timeout(length_m / speed_h)
                t_rel = env.now
                resources[ek].release(rq)
                collector.on_release(ek, beam, t_rel)
                self._mover_pos[mv_name] = b
                if str(mv_name) in self._pallet_line:
                    # 载梁台座走过一格：原先被它占着的槽位空出来了，
                    # 等位置的台座要能被唤醒（否则会在 `_pallet_changed` 上死等）。
                    self._notify_pallet(env)
                    lid_mv = str(self._pallet_line.get(str(mv_name), ""))
                    if lid_mv != "":
                        self._stage_line_head(lid_mv, env, collector)
                s = self._mover_stats.setdefault(mv_name, [0, 0.0, 0.0])
                s[1] += length_m          # 累计米
                s[2] += length_m / speed_h  # 累计小时
            if leg_edges:  # 该腿实际走了路才算一趟
                self._mover_stats[mv_name][0] += 1
            if move_lid:
                self._release_range(move_lid, move_lo, move_hi, str(mv_name))
            collector.on_step(beam, step.name, t_leg, env.now, dh=dh)

        # ④ 到位：只有"本步临时取的"才释放（绑定的那台要留给后续 move 用）
        self._mover_pos[mv_name] = to
        if str(mv_name) in self._pallet_line:
            self._notify_pallet(env)   # 让等这个槽位空出来的台座重新检查
            lid_mv2 = str(self._pallet_line.get(str(mv_name), ""))
            if lid_mv2 != "":
                self._stage_line_head(lid_mv2, env, collector)

        # ④' 荷载落下 / 补挂。这台车往后还带不带它，判据就一个 —— **移动体留不留**：
        #   · 留（`bind` 的池车、或复用本梁早先绑定的那台）：荷载一直跟着它走
        #     （台车从模板位→养护棚→存梁位，全程是 p1）；
        #   · 不留（龙门吊吊一趟就撒手）：把荷载放到目标节点上。
        # 补挂的情形：空车上门接骨架那趟（`bind` 且没有载运腿，如 pallet_to_form）——
        # 荷载是**到站这一刻才上车**的，腿是空驶腿，循环里不会挂它，所以在这里补。
        # **补挂的判据是"车确实停在了荷载所在的那个节点上"**（`load_place == to`）：
        # 台车开到模板位时，骨架可能还压在胎架上等着龙门吊 —— 那时它在 `f1f` 不假，
        # 但骨架在 `jigs`，这趟并没有接上它。少了这个条件，荷载会被挂到一台
        # **停在别处**的车上，之后 `load_place` 就跟着那台车漂走了 —— 龙门吊再想
        # 从胎架取件，取到的会是台车停的那个模板位（"吊运"变成原地不动）。
        ld = self._loads.get(load_id)
        if ld is not None and to != "":
            if ld.carrier == mv_name:
                if not keep_mover:
                    self._detach(ld, to, env.now, collector)
            elif keep_mover and self.load_place(ld.id) == to:
                self._attach(ld, mv_name, env.now, collector)

        if not keep_mover:
            resources[mv_name].release(req_m)
            collector.on_release(mv_name, beam, env.now)
        if req_pool is not None:
            resources[pool_name].release(req_pool)
            collector.on_release(pool_name, beam, env.now)
        # 没 bind 的临时台座行程：到站就回停车区，不停在站上占着一台"在用"车。
        if claimed_transient:
            self._return_pallet(str(mv_name), env, collector)

        # ⑤ 到站才算"占用"（互斥早在 ⓐ'/② 就拿到了，这里只是补上"梁真的搬到位了"）：
        #    · 目的工位（存梁位/模板位…）：梁这一刻才放上去
        #    · 移动体：bind 的这趟是空车去接骨架，梁也是这一刻才上车
        if to != "" and want_occupy and occ_rq is not None:
            collector.on_acquire(to, beam, env.now)
            bound[to] = occ_rq
        return t_start, env.now