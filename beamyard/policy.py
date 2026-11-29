"""运行时排队策略。

**能力/容量**（一个胎架池有几个、能产什么规格）归配置层；
**多个梁同时申请同一个资源时谁先拿**归这一层。

当前只有两种：
  · FCFS（默认）：裸 `request()`，与旧版逐位一致；
  · EDD：按梁的架梁紧急度请求优先级（`dispatch='edd'`）。

以后要加“按线预留 / 轮转 / 优先级”时，只改这里和 `model._req` 的调用形状 ——
**不要再把配额写进资源名**（那会把策略问题变成能力问题，和 `jig_<line>` 一样难改）。
"""
from __future__ import annotations

from typing import Any, Callable


class QueuePolicy:
    """资源排队策略的基类：默认先到先得。"""

    name = "fcfs"
    requires_priority = False

    def request(self, resource: Any, item: Any, priority_of: Callable[[Any], tuple]):
        return resource.request()


class EddPolicy(QueuePolicy):
    """按架梁紧急度排序（既有 edd 派工规则，仅排队层重排、不抢占）。"""

    name = "edd"
    requires_priority = True

    def request(self, resource: Any, item: Any, priority_of: Callable[[Any], tuple]):
        return resource.request(priority=priority_of(item))


_POLICIES = {"fcfs": QueuePolicy, "edd": EddPolicy}


def make_policy(name: str) -> QueuePolicy:
    """按名字取策略。认不出就抛 —— 不静默退回 fcfs。"""
    key = str(name or "fcfs").strip().lower()
    if key not in _POLICIES:
        raise ValueError(f"未知排队策略 {name!r}，只认 {sorted(_POLICIES)}")
    return _POLICIES[key]()
