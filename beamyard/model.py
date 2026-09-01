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
from dataclasses import dataclass
from typing import Optional

import simpy

from .config import RunConfig, ScenarioParams, _worst_of, sample_duration
from .data import BeamItem, validate_demand
from .monitor import OccRecord, ResourceStats, StatsCollector, WaitRecord, resource_stats

__all__ = [
    "ModelConfigError",
    "ModelTimeoutError",
    "ReliableResource",
    "SimulationEngine",
    "ReplicationOutput",
]


class ModelConfigError(ValueError):
    """配置/工序链定义错误（在运行前被静态检查捕获）。"""


class ModelTimeoutError(RuntimeError):
    """watchdog 触发：疑似死锁或队列无穷增长。"""


class ReliableResource(simpy.Resource):
    """非抢占式故障资源：故障时占掉 1 个容量单位，修复后释放。

    进行中的作业不被打断（相比真实停机偏乐观，量级小时级可接受；
    需要精确可改用 simpy.PreemptiveResource）。
    """

    def __init__(self, env, capacity, mtbf: float, mttr: float, rng: random.Random):
        super().__init__(env, capacity)
        self._rng = rng
        self._mtbf = mtbf
        self._mttr = mttr
        self._fail_proc = env.process(self._failure_loop())

    def _failure_loop(self):
        while True:
            yield self._env.timeout(self._rng.expovariate(1.0 / self._mtbf))
            job = self.request()
            yield job  # 等一台"占用"空出来等效于等故障被受理
            yield self._env.timeout(self._rng.expovariate(1.0 / self._mttr))
            self.release(job)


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
        caps = s.build_resource_capacities()
        self._caps = caps
        self._idx = {k: i for i, k in enumerate(caps)}  # 全局锁序

        if s.completion_event not in ("storage", "ship"):
            raise ModelConfigError(f"completion_event={s.completion_event!r}，应为 storage|ship")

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

    def _check_route_acyclic(self, typ: str, route) -> None:
        """静态检查：任何一次新请求的锁序下标必须大于当前所有已持下标。

        与运行时语义一致：release_at="start" 在本步获取前释放；
        release_at="end" 的资源在本步（含其 acquire 阶段）仍被持有，步末才释放。
        """
        held: set[str] = set()
        for step in route:
            for k in step.release:
                if k not in held:
                    raise ModelConfigError(
                        f"route[{typ}].{step.name}: release {k} 但并未持有")
            released_before = set(step.release) if step.release_at == "start" else set()
            held_at_acquire = held - released_before
            new = [k for k in step.acquire if k not in held_at_acquire]
            max_held = max((self._idx[k] for k in held_at_acquire), default=-1)
            for k in new:
                if self._idx[k] < max_held:
                    raise ModelConfigError(
                        f"route[{typ}].{step.name}: 请求 {k}(锁序{self._idx[k]}) 时 "
                        f"仍持有更高锁序资源(最大{max_held})，可能造成循环等待。"
                        f"请调整该步顺序：先 release 高锁序资源再 acquire。")
            held = (held_at_acquire - set(step.release)) | set(step.hold)

    # ------------------------------------------------------------------
    # 复现执行
    # ------------------------------------------------------------------
    def _guard_h(self) -> float:
        """watchdog 上界：所有梁串行最悲观节拍之和（含架梁等待）× 5 + 余量。"""
        worst = 0.0
        for item in self.cfg.demand:
            total = item.release_time
            for s in self.cfg.routes[item.beam_type]:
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
        caps = self._caps
        resources: dict[str, simpy.Resource] = {}
        for key, cap in caps.items():
            if cap < 1:
                continue
            rel = s.reliability.get(key)
            resources[key] = (
                ReliableResource(env, cap, *rel, self.rng) if rel
                else simpy.Resource(env, cap)
            )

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
        )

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
        idx = self._idx
        produce_time: Optional[float] = None

        for step in route:
            t_step_start = env.now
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
                req = resources[k].request()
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

            collector.on_step(beam, step.name, t_step_start, t_end)
            if step.name == "move":
                produce_time = t_end

        ship_time = t_end if "t_end" in locals() else (produce_time or 0.0)
        if produce_time is None:
            produce_time = ship_time
        collector.on_beam_done(beam, produce_time, ship_time)