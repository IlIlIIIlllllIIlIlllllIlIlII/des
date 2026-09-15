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
from .monitor import OccRecord, ResourceStats, StatsCollector, WaitRecord, resource_stats

__all__ = [
    "ModelConfigError",
    "ModelTimeoutError",
    "ReliableResource",
    "ReliablePriorityResource",
    "SimulationEngine",
    "ReplicationOutput",
]

# edd 派工下故障请求的优先级：比任何梁的 (urg, seq) 都靠后 → 故障只在
# 现场空闲或已无梁等待时受理，永不抢梁的槽。类型与梁请求保持同构 (float, int)。
_FAIL_PRIORITY = (float("inf"), 10**9)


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
        self._mover_stats = {}
        self._validate()

    # ------------------------------------------------------------------
    # 初始化校验
    # ------------------------------------------------------------------
    def _validate(self) -> None:
        s: ScenarioParams = self.cfg.scenario
        validate_demand(self.cfg.demand, self.cfg.routes)
        if (s.install_start is None) != (s.install_per_day is None):
            raise ModelConfigError(
                "install_start 与 install_per_day 必须同时给出（或都不给）")
        self._caps_base = s.build_resource_capacities()  # 普通资源（route 检查/锁序基准）
        self._caps = self.cfg.full_capacity_registry()   # 全量：普通 + 移动体 + 轨道段
        self._idx = {k: i for i, k in enumerate(self._caps)}  # 全局锁序
        if s.dispatch not in ("fcfs", "edd"):
            raise ModelConfigError(f"dispatch={s.dispatch!r}，应为 'fcfs'|'edd'")
        self._edd = (s.dispatch == "edd")   # edd：按架梁紧急度派工
        self._seq = {it.beam_id: i for i, it in enumerate(self.cfg.demand)}  # 需求序，打破平局
        self._validate_moves()

        if s.completion_event not in ("storage", "ship"):
            raise ModelConfigError(f"completion_event={s.completion_event!r}，应为 storage|ship")

        caps = self._caps_base

        for typ, route in self.cfg.routes.items():
            for step in route:
                for k in (step.acquire + step.hold + step.release):
                    if k not in caps:
                        raise ModelConfigError(
                            f"route[{typ}].{step.name} 引用了未注册资源 {k!r}，"
                            f"可用：{sorted(caps)}"
                        )
                if any(caps[k] < 1 for k in step.acquire + step.hold if k in caps):
                    bad = [k for k in step.acquire + step.hold if k in caps and caps[k] < 1]
                    raise ModelConfigError(
                        f"route[{typ}].{step.name} 所需资源容量为 0：{bad}")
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
                                          require_empty_at_end=True,
                                          scope=f"parallel[{typ}.{sub_name}]")

    def _validate_moves(self) -> None:
        """校验 move 步引用与轨道/移动体定义的一致性（主路线与并行子路线统一）。"""
        base_keys = set(self._caps_base)
        scan = []
        for typ, route in self.cfg.routes.items():
            for st in route:
                if st.move:
                    scan.append((f"route[{typ}].{st.name}", st))
        for typ, subs in self.cfg.parallel.items():
            for sub_name, sub in subs.items():
                for st in sub:
                    if st.move:
                        scan.append((f"parallel[{typ}.{sub_name}].{st.name}", st))

        for label, st in scan:
            mv_name = st.move["mover"]
            to_spec = st.move["to"]
            to_list = [to_spec] if isinstance(to_spec, str) else list(to_spec)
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
                    self._check_mover_move(label, member, to_list, pickup)
                continue
            if mv_name not in self.cfg.movers:
                raise ModelConfigError(
                    f"{label}: 引用未定义移动体 {mv_name!r}；已定义 {sorted(self.cfg.movers)}")
            if mv_name in base_keys:
                raise ModelConfigError(
                    f"{label}: 移动体名 {mv_name!r} 与普通资源键冲突，请改名")
            self._check_mover_move(label, mv_name, to_list, pickup)

    def _beam_location(self, mover: str, held: dict, bound: dict,
                       beam_label: str = "") -> Optional[str]:
        """取件点 = 本梁此刻所在的那个「**有位置的**」载体节点（运行时才知道，写不进配置）。

        按优先级找第一台能定位的载体：
          bound 里的移动体 → bound 里的工位 → held 里的移动体 → held 里的工位。
        （`bound` = 运行时绑定的物理载体：`bind` 派工挑中的台车、`occupy` 占下的工位；
          `held` = 静态 acquire 的；两层都查，是为了"胎架→移动台座"这类将来留口子。）

        **「有位置」= 能映射到本移动体轨道上的某个节点**，只有两类成立：
          · 移动体（台车/龙门吊）→ `_mover_pos[它]`（实时，随走随变，所以要过第二道闸门）
          · 轨道节点（存梁位/养护棚/将来的胎架位）→ 节点自己（固定）
        其它都**没有位置，静默跳过**：`bed`/`jig` 这类扁平容量池只有数量、没有"在哪"；
        `pallet` 是"我占着一台"的池令牌、不是车；轨道段是碰撞锁。

        **两道闸门**：① 它得真的挂在这片梁身上；② 解出来的节点得在本移动体的轨道上。
        第 ② 条不满足（如台车正停在移动体轨道上没有的节点）是**配置/拓扑错误**，
        直接报错 —— 静默退回"从当前位置出发"正是 `to_truck` 那个 bug 藏了几百小时的
        原因（不报错、不违反任何不变量、只在回放画面上看得见）。见 `godot/TODO.md` 第 11 条。

        一台都定位不到时返回 None，调用方退回"从当前位置出发"（与"无取件点"同义）。
        """
        pos = self.cfg.tracks[self.cfg.movers[mover].track].positions
        unreachable: list[tuple[str, str]] = []
        for src in (bound, held):
            for k in src:
                if k in self.cfg.movers:
                    node = self._mover_pos[k]
                    if node in pos:
                        return node
                    unreachable.append((k, node))   # 有位置，但本移动体够不着
            for k in src:
                if k in pos:
                    return k
        if unreachable:
            k, node = unreachable[0]
            raise ModelConfigError(
                f"{beam_label}: from_bound 的取件点解析到 {k} 此刻在 {node!r}，不在移动体 "
                f"{mover} 的轨道 {self.cfg.movers[mover].track} 上 {list(pos)}"
                f" —— 梁在移动体到不了的地方（配置/拓扑有错）")
        return None

    def _pickup_node(self, mv_name: str, frm) -> str:
        """取件点：单点名直接用；数组则取**本车轨道上的第一个候选**
        （多线各自成环 → 各回各线的起点）；都没有就退回第一个。"""
        if isinstance(frm, str):
            return frm
        tr = self.cfg.tracks[self.cfg.movers[mv_name].track].positions
        for t in frm:
            if str(t) in tr:
                return str(t)
        return str(frm[0])

    def _deadhead_len(self, mover: str, to: str) -> float:
        """mover 当前位置沿环(顺时针)到 to 的边长和；已在 to 则为 0。"""
        return sum(l for _a, _b, l in self._route_edges(mover, to))

    def _check_mover_move(self, label: str, mv_name: str, to_list: list,
                          pickup: Optional[object]) -> None:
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
        on_track = [t for t in to_list if t in positions]
        if not on_track:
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
    ) -> None:
        """静态检查：任何一次新请求的锁序下标必须大于当前所有已持下标。

        与运行时语义一致：release_at="start" 在本步获取前释放；
        release_at="end" 的资源在本步（含其 acquire 阶段）仍被持有，步末才释放。
        并行步：进入时不得有继承持有，引用的子路线名必须已定义，不得命名 move；
        子路线结束时须已释放全部资源（require_empty_at_end）。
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

    # ------------------------------------------------------------------
    # 复现执行
    # ------------------------------------------------------------------
    def _track_worst_move(self, mover: str) -> float:
        """move 步最坏时长 = 整环周长 / 速度（一次 move 至多绕一圈）。

        移动体池：取各成员最坏值中的最大值（池内每台车都可能被选到）。
        """
        members = self.cfg.mover_pools.get(mover)
        if members is not None:
            return max(self._track_worst_move(m) for m in members)
        mv = self.cfg.movers[mover]
        total_m = sum(l for _a, _b, l in self.cfg.track_forward_edges(mv.track))
        return total_m / (mv.speed * 3600.0)

    def _worst_move_h(self, step) -> float:
        """move 步最坏时长：基础=整环/speed；带取件点（from / from_bound）时
        先空驶≤1环、再载运≤1环 → ×2。"""
        h = self._track_worst_move(step.move["mover"])
        return h * 2 if ("from" in step.move or step.move.get("from_bound")) else h

    def _guard_h(self) -> float:
        """watchdog 上界：所有梁串行最悲观节拍之和（含架梁等待/走行）× 5 + 余量。"""
        worst = 0.0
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
            worst = max(worst, total)
        return worst * 5.0 + 5000.0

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
        self._mover_stats = {}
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
                    if self._edd else ReliableResource(env, cap, *rel, self.rng)
                )
            else:
                resources[key] = (simpy.PriorityResource(env, cap) if self._edd
                                  else simpy.Resource(env, cap))

        collector = StatsCollector(record_steps=detail)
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
        """按派工规则请求资源（edd 带 priority，fcfs 裸 request，行为与旧版一致）。"""
        res = resources[key]
        if self._edd:
            return res.request(priority=self._priority_of(item))
        return res.request()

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
            if step.name == "move":
                produce_time = t_end

        # 兜底：路线走完仍握着的运行时绑定（配置漏了 release_* 步骤）在这里还掉，
        # 否则监控里会留下一条永不闭合的占用。
        for k in sorted(bound):
            resources[k].release(bound.pop(k))
            collector.on_release(k, beam, env.now)

        ship_time = t_end if route else (produce_time or 0.0)
        if produce_time is None:
            produce_time = ship_time
        collector.on_beam_done(beam, produce_time, ship_time)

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
        # 按类型释放：release_bound 只管移动体（含池槽），release_slot 只管目标位资源
        if step.release_bound or step.release_slot:
            for k in sorted(bound):
                is_moverish = k in self.cfg.movers or k in self.cfg.mover_pools
                if (is_moverish and step.release_bound) or (not is_moverish and step.release_slot):
                    resources[k].release(bound.pop(k))
                    collector.on_release(k, beam, env.now)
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

        collector.on_step(beam, step.name, t_start, t_end)
        return t_start, t_end

    # ------------------------------------------------------------------
    # 并行子工序（fork/join）
    # ------------------------------------------------------------------
    def _run_sub_route(self, env, item, route, sub_name, resources, collector):
        """执行一条并行子路线：独立 held（空开始，结束必须为空）。"""
        held: dict[str, object] = {}
        bound: dict[str, object] = {}
        for step in route:
            if step.move:
                yield from self._exec_move(env, item, step, resources, collector, held, bound)
            else:
                yield from self._exec_step(env, item, step, resources, collector, held, bound)
        if held or bound:  # 静态校验已保证；运行期兜底
            raise ModelConfigError(
                f"[{item.beam_id}] 并行子工序 {sub_name} 结束仍持有资源 "
                f"{sorted(set(held) | set(bound))}")
        return env.now

    def _run_parallel(self, env, item, step, resources, collector, held, bound):
        """fork/join：同时启动各子路线进程，全部完成后合拢返回 (t_fork, t_join)。"""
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
        td = self.cfg.tracks[mv.track]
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
        var_on_track = self.cfg.tracks[self.cfg.movers[mv_name].track].positions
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
            else:
                rq.cancel()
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
        pool_name = step.move["mover"]
        to_spec = step.move["to"]
        want_bind = bool(step.move.get("bind"))
        want_occupy = bool(step.move.get("occupy"))
        t_start = env.now

        # ⓐ 选移动体：本梁已绑定的 → 直接复用；否则池派工；再否则就是具体移动体名
        pool = self.cfg.mover_pools.get(pool_name)
        req_pool = None
        mv_name: Optional[str] = None
        if pool is not None:
            for member in pool:
                if member in bound:
                    mv_name = member   # 全程沿用本梁登车时绑定的那台
                    break
        # ⓐ' 目标位**能在取移动体之前**定下来的（单点名 / 非池 / 池里已绑定给本梁的那台车）
        #     → 先把位置占下来，再去取车搬梁："有地方放才去搬"。
        #     对龙门吊这是**必须**的：存梁位靠"装车"（`to_truck`）腾出来，而装车又要用龙门吊 ——
        #     若先独占龙门吊再排队等台座，就没人腾得出台座（死锁）。
        #     池要现派车时目标位依赖抽到的那台车，只能等派完车、出发前再占（见 ②）。
        occ_rq = None
        to = ""

        if mv_name is None and pool is not None:
            # 池派工：先占池容量槽排队（fcfs/edd 派工作用于池上），再挑一台空闲台车
            collector.on_wait_start(pool_name, beam, step.name, env.now)
            req_pool = self._req(resources, pool_name, item)
            yield req_pool
            collector.on_acquire(pool_name, beam, env.now)
            pickup0 = step.move.get("from")
            if pickup0 is None:
                # 无取件点：任取第一台空闲车
                for member in pool:
                    if resources[member].count == 0:
                        mv_name = member
                        break
            else:
                # 有取件点：选空驶回位最短者；平局则选累计走行最少者（均衡负载）
                best_dist = float("inf")
                best_member: Optional[str] = None
                for member in pool:
                    if resources[member].count != 0:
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
            if mv_name is None:
                raise ModelConfigError(
                    f"移动体池 {pool_name} 无空闲台车（池容量与成员数不一致）")
        elif mv_name is None:
            mv_name = pool_name

        # ⓐ'' 移动体定了（单点名 / 非池 / 池里已绑定给本梁的那台车）→ 目标位可以现在就选。
        #     **先把位置占下来，再去独占移动体** —— "有地方放才去搬"。
        #     顺序不能反：存梁位靠"装车"（`to_truck`）腾出来，而装车又要用龙门吊；
        #     若先独占龙门吊再排队等台座，四个台座全被等装车的梁占着、龙门吊又被等台座的梁
        #     占着，谁也动不了（实测就是这么死锁的）。
        if isinstance(to_spec, str) or pool is None or mv_name in bound:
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
            # 至于"空车那趟不该上梁的颜色"，由下面的**腿名 `@空驶`** 解决（回放现成的规则）。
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
            # 取件点 = 本梁此刻所在的那个**有位置的**载体：
            # 卸梁那步绑的是台车（梁就在那台车上）；装车那步绑的是存梁位
            # （台座已在 place_storage 放走，梁停在哪个存梁位只有运行时才知道）——
            # 同一个开关、同一套解析，不必为每种"从 A 吊到 B"各写一条规则。
            pickup = self._beam_location(mv_name, held, bound, beam) or origin
        elif "from" in step.move:
            pickup = self._pickup_node(mv_name, step.move["from"])
        else:
            pickup = origin
        has_deadhead = pickup != origin
        # 腿名决定回放上不上"载着梁"的颜色：`@空驶` = 空车在跑。
        #  · 有取件点：先去取件的空驶腿 + 载梁腿
        #  · bind 且无取件点（如 pallet_to_form）：这一趟**就是空车开过去接骨架**，
        #    梁此刻还在胎架上、要到站才上车 —— 所以也标空驶（否则回放把空车画成载着梁）
        legs = []
        if has_deadhead:
            legs.append((f"{step.name}@空驶", pickup))  # 空驶腿：当前位置→取件点
            legs.append((step.name, to))
        elif want_bind:
            legs.append((f"{step.name}@空驶", to))
        else:
            legs.append((step.name, to))

        # ③ 逐腿逐边：req 段 → timeout(边长/速度) → release
        mv = self.cfg.movers[mv_name]
        speed_h = mv.speed * 3600.0  # 米/小时
        for rec_name, leg_to in legs:
            t_leg = env.now
            leg_edges = self._route_edges(mv_name, leg_to)
            for a, b, length_m in leg_edges:
                ek = self.cfg.segment_key(mv.track, a, b)
                collector.on_wait_start(ek, beam, rec_name, env.now)
                rq = self._req(resources, ek, item)
                yield rq
                # 段键与方向无关（同一物理段两向互斥），所以**实际走行方向**（a→b）
                # 和**腿名**（带 @ 即空驶）一并报上去 —— 回放据此直接画，不必再反推。
                collector.on_acquire(ek, beam, env.now, step=rec_name, frm=a, to=b)
                yield env.timeout(length_m / speed_h)
                t_rel = env.now
                resources[ek].release(rq)
                collector.on_release(ek, beam, t_rel)
                self._mover_pos[mv_name] = b
                s = self._mover_stats.setdefault(mv_name, [0, 0.0, 0.0])
                s[1] += length_m          # 累计米
                s[2] += length_m / speed_h  # 累计小时
            if leg_edges:  # 该腿实际走了路才算一趟
                self._mover_stats[mv_name][0] += 1
            collector.on_step(beam, rec_name, t_leg, env.now)

        # ④ 到位：只有"本步临时取的"才释放（绑定的那台要留给后续 move 用）
        self._mover_pos[mv_name] = to
        if not keep_mover:
            resources[mv_name].release(req_m)
            collector.on_release(mv_name, beam, env.now)
        if req_pool is not None:
            resources[pool_name].release(req_pool)
            collector.on_release(pool_name, beam, env.now)

        # ⑤ 到站才算"占用"（互斥早在 ⓐ'/② 就拿到了，这里只是补上"梁真的搬到位了"）：
        #    · 目的工位（存梁位/模板位…）：梁这一刻才放上去
        #    · 移动体：bind 的这趟是空车去接骨架，梁也是这一刻才上车
        if to != "" and want_occupy and occ_rq is not None:
            collector.on_acquire(to, beam, env.now)
            bound[to] = occ_rq
        return t_start, env.now