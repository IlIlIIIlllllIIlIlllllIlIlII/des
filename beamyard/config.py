"""配置层：数据类、工序链 route 表、默认需求计划、TOML 加载/导出。

设计要点：
- 工序链是**表驱动**的：每片梁沿一条 ``tuple[StepDef, ...]`` 走各工序，
  增删工序、调整顺序只需改这里,模型引擎 ``model.py`` 不用动。
- StepDef 的资源键字段（引擎对表的解释见 model.py）：
    acquire   — 本步需要新获取的资源（已在手中的自动跳过）；
    hold      — 本步**新获取**且需要跨步保留的资源（从旧步继承的持有自动延续，
                无需在此声明；声明必须 ⊆ acquire）；
    release   — 本步要释放的已在手资源；
    release_bound / release_slot / release_slots
              — 释放运行时绑定的实体：台座（bound）或目标位资源（slot）；
                release_slots 只放名单里的工位（台座 form4→cure4 后只放 form4）；
    release_at— 释放时机："end"(默认)= 本步作业完成后释放（物理自然语义，
                如拆模完成台座才空出）；"start"= 本步开始前先释放再获取
                （如装车一开始存梁位就腾出，且避免与获取的龙门吊产生循环等待）；
    wait_until— 动态等待："install"= 本步等待到该梁 install_h（架梁/放行时刻）为止，
                duration = max(0, install_h - env.now)；install_h 为空则视为 0（立即返回）；
    at        — 本步**开工时**（acquire 的资源都到手了）把**荷载**放到这个节点上
                （"骨架此刻在胎架上"那种陈述）。值必须是某条轨道的节点名（静态校验）。
                位置**持续有效**到下一次 move 步把它搬走（`_attach`/`_detach` 改写），
                物理上对得上：绑扎完骨架还在胎架上，直到龙门吊把它吊走。
                注意时刻是**开工**不是**排队**：骨架绑在胎架上，前提是这一步真的拿到了
                胎架（容量 1，别人占着时它的骨架不可能在那张胎架上）。
- 资源持有不再显式声明"继续持有"，凡未 release 的都自动延续。
- 无环保证：引擎强制"只向更高锁序资源发起新请求；有较低序资源在手时先 release"，
  因此存梁/装车等步骤不会形成循环等待（详见 model.py 与 README）。
"""
from __future__ import annotations

import random
import sys
from dataclasses import asdict, dataclass, field, replace
from pathlib import Path
from typing import Optional, Union

try:  # Python >= 3.11 内建
    import tomllib
except ImportError:  # pragma: no cover
    import tomli as tomllib  # type: ignore[no-redef]

__all__ = [
    "DurationSpec",
    "Triangle",
    "StepDef",
    "ScenarioParams",
    "LineDef",
    "BeamTypeDef",
    "RunConfig",
    "DEFAULT_ROUTES",
    "DEFAULT_DEMAND",
]


# --------------------------------------------------------------------------
# 时长与工序步
# --------------------------------------------------------------------------

@dataclass(frozen=True)
class Triangle:
    """三角分布（PERT 风格）节拍输入：low / mode / high（小时）。"""

    low: float
    mode: float
    high: float

    def sample(self, rng: random.Random) -> float:
        return rng.triangular(self.low, self.high, self.mode)


DurationSpec = Union[float, Triangle]  # 标量 = 常数节拍


def _worst_of(spec: DurationSpec) -> float:
    return spec.high if isinstance(spec, Triangle) else float(spec)


@dataclass(frozen=True)
class StepDef:
    """工序链中的一步。字段含义见模块 docstring。"""

    name: str
    process_time: DurationSpec
    acquire: tuple[str, ...] = ()
    hold: tuple[str, ...] = ()
    release: tuple[str, ...] = ()
    release_at: str = "end"    # "end"(默认) | "start"，见模块 docstring
    wait_until: str = ""       # ""(默认) | "install"，见模块 docstring
    wait_free: str = ""        # ""(默认) | 资源键：等待该资源空闲（不占用），期间已持有保持
    parallel: tuple[str, ...] = ()  # 并行子工序名列表（fork/join，引用 RunConfig.parallel）
    move: dict = field(default_factory=dict)  # 见下方 move 键说明；非空=纯移动步
    at: str = ""               # 本步开始时把荷载放到这个节点上（轨道节点名）；见模块 docstring
    # 释放"运行时绑定的实体"（名字运行时才知道，配置里写不出来）：
    #   release_bound = 释放 move.bind 绑定的**移动体**（连它占的池槽一起）
    #   release_slot  = 释放 move.occupy 占住的**全部目标位资源**（如存梁位）
    #   release_slots = 只释放这几个**指定**目标位。台座 form4→cure4 时只能放
    #                   form4，不能把刚占上的 cure4 一起放掉；空 = 不按名单释放。
    # 时机通常不同：卸梁那一刻放台座，架子梁放行时才腾存梁位。
    release_bound: bool = False
    release_slot: bool = False
    release_slots: tuple[str, ...] = ()
    # 产成口径：本步是 KPI 的"产出完成"时刻（入存梁/交付），替代
    # `step.name == "move"` 的隐式约定。允许用于 move 步；parallel/wait_free 不允许。
    produces: bool = False
    # 并行 fork 结束时，各分支**交给主路线继续持有**的资源（分支里 hold 的东西）。
    # 只用于 parallel 步；运行时 join 后把分支句柄并回主路线，主路线再用
    # release 归还。这样“骨架还在胎架上”时胎架不会被下一片梁抢走。
    hand_off: tuple[str, ...] = ()
    # 并行 fork 结束时各分支交给主路线继续持有的**绑定实体**（bind 的台座/池槽、
    # occupy 的目标位资源）。运行时会连同被派工的移动体成员一起并回 `bound`；
    # 这里列池名/工位名即可，成员名运行时才知道，由"成员属于已列池"放行。
    hand_off_bound: tuple[str, ...] = ()
    # 多产出物：本步 at/move 作用在哪个产出物上（空 = 主梁 load）。
    # key 由流程编译器限定（flow_id/artifact_key），避免跨流程撞名。
    load: str = ""
    # 本步开始时创建这些产出物 Load（如绑扎产出顶板骨架）。
    produces_loads: tuple[str, ...] = ()
    # 本步结束时移除这些产出物 Load（如入模/装配后骨架并入梁体）。
    consumes_loads: tuple[str, ...] = ()

    def __post_init__(self) -> None:
        if self.release_at not in ("end", "start"):
            raise ValueError(f"StepDef['{self.name}'].release_at 应为 end|start，"
                             f"实际 {self.release_at!r}")
        if self.wait_until not in ("", "install"):
            raise ValueError(f"StepDef['{self.name}'].wait_until 应为 ''|'install'，"
                             f"实际 {self.wait_until!r}")
        if self.produces and (self.parallel or self.wait_free):
            raise ValueError(
                f"StepDef['{self.name}']: produces 只能标在普通步或 move 步上，"
                f"不能与 parallel/wait_free 同时出现")
        if self.hand_off:
            if not self.parallel:
                raise ValueError(
                    f"StepDef['{self.name}']: hand_off 只能写在 parallel 步上")
            if len(set(self.hand_off)) != len(self.hand_off):
                raise ValueError(
                    f"StepDef['{self.name}']: hand_off 有重复资源 {self.hand_off}")
            if any(not k for k in self.hand_off):
                raise ValueError(
                    f"StepDef['{self.name}']: hand_off 元素不能为空串")
        if self.hand_off_bound:
            if not self.parallel:
                raise ValueError(
                    f"StepDef['{self.name}']: hand_off_bound 只能写在 parallel 步上")
            if len(set(self.hand_off_bound)) != len(self.hand_off_bound):
                raise ValueError(
                    f"StepDef['{self.name}']: hand_off_bound 有重复 {self.hand_off_bound}")
            if any(not k for k in self.hand_off_bound):
                raise ValueError(
                    f"StepDef['{self.name}']: hand_off_bound 元素不能为空串")
        if self.load and (self.parallel or self.wait_free):
            raise ValueError(
                f"StepDef['{self.name}']: load 只能写在普通步或 move 步上")
        if self.produces_loads or self.consumes_loads:
            if self.parallel or self.move or self.wait_free:
                raise ValueError(
                    f"StepDef['{self.name}']: produces_loads/consumes_loads "
                    f"不能与 parallel/move/wait_free 同时出现")
            for flag, keys in (("produces_loads", self.produces_loads),
                               ("consumes_loads", self.consumes_loads)):
                if len(set(keys)) != len(keys):
                    raise ValueError(
                        f"StepDef['{self.name}']: {flag} 有重复 key {keys}")
                if any(not k for k in keys):
                    raise ValueError(
                        f"StepDef['{self.name}']: {flag} 元素不能为空串")
            inter = set(self.produces_loads) & set(self.consumes_loads)
            if inter:
                raise ValueError(
                    f"StepDef['{self.name}']: 同一步不能既产出又消耗 {sorted(inter)}")
        if self.release_slots:
            if self.parallel or self.move or self.wait_free:
                raise ValueError(
                    f"StepDef['{self.name}']: release_slots 不能与 "
                    f"parallel/move/wait_free 同时出现")
            if self.release_slot:
                raise ValueError(
                    f"StepDef['{self.name}']: release_slot（全部）与 "
                    f"release_slots（指定名单）只能二选一")
            if len(set(self.release_slots)) != len(self.release_slots):
                raise ValueError(
                    f"StepDef['{self.name}']: release_slots 有重复 {self.release_slots}")
            if any(not k for k in self.release_slots):
                raise ValueError(
                    f"StepDef['{self.name}']: release_slots 元素不能为空串")
        if self.parallel:
            if self.process_time != 0.0 or self.acquire or self.hold or self.release \
                    or self.release_at != "end" or self.wait_until:
                raise ValueError(
                    f"StepDef['{self.name}']: parallel 步不允许带 process_time/acquire/"
                    f"hold/release/release_at/wait_until（资源都在子路线里）")
            if any(not s for s in self.parallel):
                raise ValueError(f"StepDef['{self.name}']: parallel 元素不能为空串")
        if self.wait_free:
            if (not isinstance(self.wait_free, str)) or not self.wait_free.strip():
                raise ValueError(f"StepDef['{self.name}'].wait_free 必须是非空资源键")
            if self.process_time != 0.0 or self.acquire or self.hold or self.release \
                    or self.release_at != "end" or self.wait_until or self.parallel or self.move:
                raise ValueError(
                    f"StepDef['{self.name}']: wait_free 步不允许带 process_time/acquire/"
                    f"hold/release/release_at/wait_until/parallel/move（只等待资源空闲）")
        if self.move:
            if self.process_time != 0.0 or self.acquire or self.hold or self.release \
                    or self.release_at != "end" or self.wait_until or self.parallel or self.wait_free:
                raise ValueError(
                    f"StepDef['{self.name}']: move 步不允许带 process_time/acquire/"
                    f"hold/release/release_at/wait_until/parallel/wait_free（纯移动步）")
            allowed = {"mover", "to", "to_bound", "from", "from_bound", "bind",
                       "occupy", "empty_by_gantry"}
            unknown = set(self.move) - allowed
            if "mover" not in self.move or unknown:
                raise ValueError(
                    f"StepDef['{self.name}'].move 需含 mover 与 to|to_bound"
                    f"（可选 from=取件点、bind=绑定台座、occupy=占用目标位资源），"
                    f"实际 {self.move}")
            if not self.move.get("mover"):
                raise ValueError(
                    f"StepDef['{self.name}'].move 的 mover 不能为空")
            # 目标位：写死的 `to` 与运行时的 `to_bound` **恰好给一个**。
            # to_bound = 本梁绑定的那台车此刻在哪就去哪 —— 吊运步里 mover 是龙门吊、
            # 绑定的车是台车，两者不是同一个，"送到哪儿"只有运行时才知道。
            given_to = [k for k in ("to", "to_bound") if k in self.move]
            if len(given_to) != 1:
                raise ValueError(
                    f"StepDef['{self.name}'].move 的 to 与 to_bound 必须恰好给一个，"
                    f"实际 {given_to or '都没给'}")
            if self.move.get("to_bound") and self.move.get("bind"):
                raise ValueError(
                    f"StepDef['{self.name}']: move 的 to_bound 与 bind 不能同时给 —— "
                    f"to_bound 去的是**本梁早先某步绑定**的那台车所在处，"
                    f"bind 是这一步才挑车绑定，说的不是一台车")
            if "to_bound" in self.move and not isinstance(self.move["to_bound"], bool):
                raise ValueError(
                    f"StepDef['{self.name}'].move 的 to_bound 必须是 true/false，"
                    f"实际 {self.move['to_bound']!r}")
            if "from" in self.move:
                frm = self.move["from"]
                if isinstance(frm, str):
                    ok = bool(frm.strip())
                elif isinstance(frm, (list, tuple)):
                    ok = bool(frm) and all(isinstance(t, str) and t.strip() for t in frm)
                else:
                    ok = False
                if not ok:
                    raise ValueError(
                        f"StepDef['{self.name}'].move 的 from 必须是非空位置名"
                        f"（或位置名数组：多线各自成环时只在本车轨道上挑），"
                        f"实际 {frm!r}")
            if "to" not in self.move:
                to_spec = None         # to_bound：目标运行时才知道，静态没有可查的
            else:
                to_spec = self.move["to"]
                if isinstance(to_spec, str):
                    if not to_spec.strip():
                        raise ValueError(f"StepDef['{self.name}'].move 的 to 不能为空串")
                elif isinstance(to_spec, (list, tuple)):
                    if not to_spec or any(not isinstance(t, str) or not t.strip()
                                          for t in to_spec):
                        raise ValueError(
                            f"StepDef['{self.name}'].move 的 to 若为数组，"
                            f"必须是非空的非空位置名列表，实际 {to_spec!r}")
                    if len(set(to_spec)) != len(to_spec):
                        raise ValueError(
                            f"StepDef['{self.name}'].move 的 to 数组不能有重复位置：{to_spec!r}")
                else:
                    raise ValueError(
                        f"StepDef['{self.name}'].move 的 to 必须是位置名或位置名数组，"
                        f"实际 {to_spec!r}")
            for flag in ("bind", "occupy", "from_bound", "empty_by_gantry"):
                if flag in self.move and not isinstance(self.move[flag], bool):
                    raise ValueError(
                        f"StepDef['{self.name}'].move 的 {flag} 必须是 true/false，"
                        f"实际 {self.move[flag]!r}")
            if self.move.get("from_bound") and "from" in self.move:
                raise ValueError(
                    f"StepDef['{self.name}']: move 的 from 与 from_bound 不能同时给"
                    f"（from_bound = 取件点取本梁此刻所在的那个有位置的载体："
                    f"绑定的台车 / occupy 占住的工位，运行时才知道）")
            if self.move.get("occupy") and not isinstance(to_spec, (list, tuple)):
                raise ValueError(
                    f"StepDef['{self.name}']: occupy 只用于 to 为数组"
                    f"（在候选位里挑一个空闲的）")
        if self.at:
            if not isinstance(self.at, str):
                raise ValueError(
                    f"StepDef['{self.name}'].at 必须是节点名（字符串），实际 {self.at!r}")
            if self.move:
                raise ValueError(
                    f"StepDef['{self.name}']: at 与 move 不能同时给"
                    f"（move 步的荷载位置由上车/落地的那个节点决定，不由声明决定）")
            if self.parallel:
                raise ValueError(f"StepDef['{self.name}']: at 不能与 parallel 同时出现")
            if self.wait_free:
                raise ValueError(
                    f"StepDef['{self.name}']: at 不能与 wait_free 同时出现"
                    f"（wait_free 步只等待资源空闲，不做事）")
        for flag in ("release_bound", "release_slot"):
            if getattr(self, flag):
                if self.move:
                    raise ValueError(
                        f"StepDef['{self.name}']: {flag} 用于普通步（释放本梁运行时绑定的实体），"
                        f"不能与 move 同时出现")
                if self.parallel:
                    raise ValueError(f"StepDef['{self.name}']: {flag} 不能与 parallel 同时出现")
        if not set(self.hold).issubset(set(self.acquire)):
            raise ValueError(
                f"StepDef['{self.name}'].hold={self.hold} 超出其 acquire={self.acquire}；"
                "hold 只应列出本步新获取且需保留的资源，旧持有会自动延续。"
            )


def sample_duration(spec: DurationSpec, rng: random.Random) -> float:
    return spec.sample(rng) if isinstance(spec, Triangle) else float(spec)


@dataclass(frozen=True)
class TrackDef:
    """轨道：positions 按顺时针列出，末位连回首位，相邻边长给全。

    shared=True：该轨的轨道段资源采用**全局节点对键**（`A-B`）而非"轨道名:A-B"，
    使不同轨道上的移动体在同名同段上互斥——用于多前进线共用同一条返回/横移轨。
    """

    kind: str = "ring"     # 'ring'=闭环（跑道路线，单向绕圈） | 'path'=开放轨（直线，可往返）
    positions: tuple[str, ...] = ()
    edges: dict[str, float] = field(default_factory=dict)  # "A-B" -> 长度(米)
    shared: bool = False  # True = 轨道段键全局共享（多轨同段互斥）

    def __post_init__(self) -> None:
        if self.kind not in ("ring", "path"):
            raise ValueError(f"tracks 仅支持 kind='ring'|'path'，实际 {self.kind!r}")
        if len(self.positions) < 2:
            raise ValueError(f"{self.kind} 轨道至少 2 个位置，实际 {len(self.positions)}")
        if len(set(self.positions)) != len(self.positions):
            raise ValueError(f"{self.kind} 位置不能重复：{self.positions}")


@dataclass(frozen=True)
class MoverDef:
    """轨道移动体（龙门吊/轨道小车等）：命名实体，非容量池。"""

    track: str
    start: str  # 初始位置，必须在 track.positions 内
    speed: float  # 米/秒，>0
    # 台车沿轨长度（米）。只有停车区动态占位要用；龙门吊/老配置 = 0。
    # 生成器从布局台座站的 `plan_w_m`/`plan_d_m` 写入；**不写就不落键**，老 TOML 不变。
    length_m: float = 0.0


# --------------------------------------------------------------------------
# 产线与生产阶段（多线/多工区/多梁型的归属；调度不用，校验与报表用）
# --------------------------------------------------------------------------

LINE_KINDS = ("flexible_ring", "external_mold_quick")


@dataclass(frozen=True)
class LineDef:
    """一条产线的静态身份。

    产线 = 一条前进轨；`stations/storage/truck` 是它名下的工位 id。
    这些归属**只用于校验与报表**：引擎调度仍按路线里的池/候选位走。
    """

    line_id: str
    zone: str = ""
    kind: str = "flexible_ring"
    display_name: str = ""
    pallets: int = 0
    template: str = ""
    # 本线规格（MVP 不换型）：0/空 = 未声明（老配置）。
    length_m: float = 0.0
    section: str = ""
    # 本线能接受的梁型 mold 值（"" / edge / mid）；空元组 = 未声明。
    molds: tuple[str, ...] = ()
    # 每个模板工位的规格：{工位 id: {length_m, section, mold}}。
    # 空 = 老配置（不做逐工位校验）；生成器按它把型绑到兼容模板位，
    # 后端归属校验用它拦住手改/AI 链把梁塞进不匹配的模板位。
    form_specs: dict[str, dict] = field(default_factory=dict)
    pallet_pool: str = ""     # 本线台座池，如 pallet_L08
    gantry_pool: str = ""     # 本区龙门吊池，如 gantry_Z2
    stations: tuple[str, ...] = ()
    storage: tuple[str, ...] = ()
    truck: tuple[str, ...] = ()

    def __post_init__(self) -> None:
        if not self.line_id:
            raise ValueError("[lines.*] 缺 line_id")
        if self.kind not in LINE_KINDS:
            raise ValueError(
                f"产线 {self.line_id}: kind={self.kind!r} 认不出（只认 {LINE_KINDS}）")


@dataclass(frozen=True)
class BeamTypeDef:
    """一个生产阶段：梁型 × 产线 × 时间窗。

    `key` 是 `[[routes.*]]` 的键；`label` 是给人看的中文梁型。
    同一个中文梁型可以出现在多条产线（如 25 米箱梁跨两个工区）。
    """

    key: str
    label: str = ""
    line: str = ""
    zone: str = ""
    kind: str = "flexible_ring"
    # 规格（可选）。**调度不读它** —— 它是生成期与归属校验信息：
    # 40m 型只能用 40m 模板位；边/中型只能用 edge/both 模板位。
    # 字段与 `beam_type_def.gd` 一一对应（tests/test_frontend_field_parity.py 有牙）。
    length_m: float = 0.0
    section: str = ""        # box | t | double_t（空 = 未指定）
    mold: str = ""           # "" | edge | mid（空 = 不区分）
    qty: int = 0
    qty_raw: float = 0.0
    rate_per_month: float = 0.0
    months: float = 0.0
    start_month: float = 0.0
    release_time_h: float = 0.0
    due_h: Optional[float] = None
    route_template: str = ""
    template: str = ""
    source: str = ""

    def __post_init__(self) -> None:
        if not self.key:
            raise ValueError("[[beam_types]] 缺 key")
        if not self.line:
            raise ValueError(f"梁型 {self.key}: 缺 line（梁型必须归属一条产线）")
        if self.kind not in LINE_KINDS:
            raise ValueError(f"梁型 {self.key}: kind={self.kind!r} 认不出")


# --------------------------------------------------------------------------
# 场景参数（一次完整配置，也是参数扫描的隔离单位）
# --------------------------------------------------------------------------

_RESOURCE_FIELDS = (
    "rebar_stations", "beds", "form_sets", "concrete_placers",
    "tension_jacks", "grout_machines", "gantry_cranes", "storage_capacity",
)


@dataclass(frozen=True)
class ScenarioParams:
    """一次配置的容量参数、行为开关与统计参数。

    容量字段的**登记顺序**即全局资源锁序（防死锁依据），不要随意调换。
    """

    name: str = "base"

    # --- 容量参数（敏感性分析 / 优化扫描对象） ---
    rebar_stations: int = 2   # 钢筋加工区
    beds: int = 5             # 制梁台座
    form_sets: int = 3        # 模板套数
    concrete_placers: int = 1 # 混凝土浇筑工位
    tension_jacks: int = 1    # 张拉设备
    grout_machines: int = 1   # 压浆设备
    gantry_cranes: int = 1    # 龙门吊/提梁机
    storage_capacity: int = 12  # 存梁台位

    # --- 行为开关 ---
    truck_out: bool = True               # True=装车运出；False=skip load+wait_install 步（梁留存梁区）
    completion_event: str = "storage"    # makespan 口径："storage"(移梁完成) | "ship"(装车完成)
    dispatch: str = "fcfs"               # 资源排队派工规则："fcfs"=先到先做（默认，兼容旧行为）
                                         #   "edd"=按架梁紧急度动态派工（最早 install_h 优先，其次 due_h）
    # 台座回程模型：""/"gantry_parking" = 旧的"所有空闲台座进停车区"；
    # "line_buffer" = 台座留在产线、末端进返回轨缓冲（线上为主、缓冲只做中转）。
    pallet_return_mode: str = ""

    # --- 架梁计划（可选）：给未指定 install_h 的梁自动补架梁/放行时刻 ---
    install_start: Optional[float] = None    # 架梁开始时刻(小时)；与 install_per_day 成对使用
    install_per_day: Optional[float] = None  # 每天架梁片数（决定放行间隔 24/per_day 小时）

    # --- 统计 ---
    horizon: Optional[float] = None      # 统计窗口(小时)；None=取本次 makespan
    seed: int = 42
    replications: int = 8
    collect_detail: bool = True          # 是否记录 step 明细（甘特图/JSON）
    debug: bool = True                   # 是否开启模型不变量 assert

    # --- 可靠性（可选）：{资源键: (MTBF, MTTR) 小时}，非抢占式故障 ---
    reliability: dict[str, tuple[float, float]] = field(default_factory=dict)

    # --- 自定义资源（可选）：{资源键: 数量}，键名=工序 acquire/hold/release 里的代号 ---
    # 内置 8 类之外的资源（如蒸汽养护棚 curing_shed）写在这里，无需改代码。
    extra_resources: dict[str, int] = field(default_factory=dict)

    # --- 自定义资源显示名（可选）：{资源键: 中文全称} 报表/图例/行标签用 ---
    resource_labels: dict[str, str] = field(default_factory=dict)
    # --- 自定义资源简称（可选）：{资源键: 短名} 工序站位动画方框内用（宜短） ---
    resource_labels_short: dict[str, str] = field(default_factory=dict)

    # ------------------------------------------------------------------
    def as_dict(self) -> dict:
        return asdict(self)

    def override(self, **kwargs: object) -> "ScenarioParams":
        """浅拷贝并覆盖若干字段（参数扫描用）。"""
        return replace(self, **kwargs)

    def build_resource_capacities(self) -> dict[str, int]:
        """由容量字段映射为资源注册表；键的迭代顺序 = 全局锁序。

        `form_<mold>`（模板种类资源）必须与内置 `form` **同锁序段**：
        路线是「先装模 → 再浇筑」，若它们被追加到自定义资源末尾（锁序 9），
        就变成"持高锁序资源去申请低锁序资源"（concrete_placer=4）——
        引擎会按真死锁风险直接拒绝（`_check_route_acyclic`）。
        """
        caps = {
            "rebar_station": self.rebar_stations,
            "bed": self.beds,
            "form": self.form_sets,
        }
        # 模板种类资源紧跟 form —— 它们和 form 是同一类"模板位"。
        for k in self.extra_resources:
            if str(k).startswith("form_"):
                caps[str(k)] = int(self.extra_resources[k])
        caps.update({
            "concrete_placer": self.concrete_placers,
            "tension_jack": self.tension_jacks,
            "grout_machine": self.grout_machines,
            "gantry": self.gantry_cranes,
            "storage": self.storage_capacity,
        })
        # 其余自定义资源（可覆盖内置数量；同名键保持原位置）。
        # `parking_*` 例外：它的值是**米**不是"个数"，由引擎用 simpy.Container
        # 动态占位，不进普通资源容量表（否则会被当成 cap-N 的 Resource 统计）。
        for k, v in self.extra_resources.items():
            if str(k).startswith("form_") or str(k).startswith("parking_"):
                continue
            caps[str(k)] = v
        return {k: v for k, v in caps.items()}


# --------------------------------------------------------------------------
# 工序链默认路由
# --------------------------------------------------------------------------

# 32m 简支箱梁（高速铁路常用）
_ROUTE_B32 = (
    StepDef("rebar",     Triangle(12, 16, 20), acquire=("rebar_station",), hold=("rebar_station",)),
    StepDef("cage_to_bed", Triangle(1, 2, 3),   acquire=("bed",), hold=("bed",),
            release=("rebar_station",)),
    StepDef("formwork",  Triangle(10, 12, 14), acquire=("form",), hold=("form",)),
    StepDef("pour",      Triangle(4, 5, 6),    acquire=("concrete_placer",)),
    StepDef("cure",      48.0),
    StepDef("strip",     Triangle(6, 7, 8),    release=("bed", "form")),
    StepDef("tension",   Triangle(10, 12, 14), acquire=("tension_jack",)),
    StepDef("grout",     Triangle(8, 9, 10),   acquire=("grout_machine",)),
    StepDef("move",      Triangle(0.5, 1, 2),  acquire=("gantry", "storage"), hold=("storage",)),
    StepDef("wait_install", 0.0, wait_until="install", release=("storage",)),
    StepDef("load",      Triangle(0.5, 1, 1.5), acquire=("gantry",)),
)

# 24m T 梁（节拍更快、占用更短）
_ROUTE_T24 = (
    StepDef("rebar",     Triangle(8, 10, 12), acquire=("rebar_station",), hold=("rebar_station",)),
    StepDef("cage_to_bed", Triangle(0.5, 1, 1.5), acquire=("bed",), hold=("bed",),
            release=("rebar_station",)),
    StepDef("formwork",  Triangle(6, 8, 10),  acquire=("form",), hold=("form",)),
    StepDef("pour",      Triangle(2, 3, 4),   acquire=("concrete_placer",)),
    StepDef("cure",      24.0),
    StepDef("strip",     Triangle(4, 5, 6),   release=("bed", "form")),
    StepDef("tension",   Triangle(6, 8, 10),  acquire=("tension_jack",)),
    StepDef("grout",     Triangle(4, 5, 6),   acquire=("grout_machine",)),
    StepDef("move",      Triangle(0.5, 0.7, 1.0), acquire=("gantry", "storage"), hold=("storage",)),
    StepDef("wait_install", 0.0, wait_until="install", release=("storage",)),
    StepDef("load",      Triangle(0.4, 0.5, 0.7), acquire=("gantry",)),
)

DEFAULT_ROUTES: dict[str, tuple[StepDef, ...]] = {
    "B32": _ROUTE_B32,
    "T24": _ROUTE_T24,
}

# 并行子工序表（内置为空；由 process.toml 的 [[parallel.梁型.子名]] 定义）
DEFAULT_PARALLEL: dict[str, dict[str, tuple[StepDef, ...]]] = {}

# 所有路线中出现过的工序名集合（analyze 画甘特图用固定顺序）
STEP_ORDER: tuple[str, ...] = (
    "rebar", "cage_to_bed", "formwork", "pour", "cure", "strip",
    "tension", "grout", "move", "wait_install", "load",
)


# --------------------------------------------------------------------------
# 运行配置（一次完整运行的静态输入）
# --------------------------------------------------------------------------

@dataclass(frozen=True)
class RunConfig:
    """一次完整运行的全部静态输入：场景参数 + 工序链 + 需求计划。"""

    scenario: ScenarioParams
    routes: dict[str, tuple[StepDef, ...]] = field(default_factory=lambda: DEFAULT_ROUTES)
    demand: tuple["BeamItem", ...] = field(default_factory=lambda: DEFAULT_DEMAND)
    parallel: dict[str, dict[str, tuple[StepDef, ...]]] = field(default_factory=dict)
    tracks: dict[str, TrackDef] = field(default_factory=dict)
    movers: dict[str, MoverDef] = field(default_factory=dict)
    mover_pools: dict[str, tuple[str, ...]] = field(default_factory=dict)  # 池名 -> 成员移动体名
    # 多梁型/多工区/多产线的归属表。空 = 旧配置（单线/无归属），所有校验保持旧行为。
    lines: dict[str, LineDef] = field(default_factory=dict)
    beam_types: dict[str, BeamTypeDef] = field(default_factory=dict)
    # 多产出物类型表：key -> {label, kind}。空 = 旧配置（只有一个主梁 Load）。
    artifacts: dict[str, dict] = field(default_factory=dict)

    # ------------------------------------------------------------------
    def track_forward_edges(self, track: str) -> list:
        """返回轨道相邻边 [(a, b, 长度米), ...]；边长缺失/非正即报错。

        - `ring`：含末位→首位那条（闭环）；
        - `path`：**不含**闭环边（直线轨有尽头，"最后一站回第一站"这条边不存在）。
        """
        td = self.tracks[track]
        n = len(td.positions)
        pairs = [(td.positions[i], td.positions[(i + 1) % n]) for i in range(n)]
        if td.kind == "path":
            pairs = pairs[: n - 1]     # 不闭环：去掉末位→首位
        out = []
        for a, b in pairs:
            key = f"{a}-{b}"
            if key not in td.edges:
                raise ValueError(
                    f"轨道 {track}({td.kind}) 缺边长度 {key!r}"
                    + ("（相邻位置必须给全，含末位→首位）" if td.kind == "ring" else ""))
            if float(td.edges[key]) <= 0:
                raise ValueError(f"轨道 {track}: 边 '{key}' 长度必须 > 0")
            out.append((a, b, float(td.edges[key])))
        return out

    def segment_key(self, track: str, a: str, b: str) -> str:
        td = self.tracks.get(track)
        if td is not None and td.kind == "path":
            # 直线轨可往返：同一条物理段的两个方向必须**互斥**（否则会撞车），
            # 所以键与方向无关（两个节点名排序后拼）。
            x, y = sorted((str(a), str(b)))
            return f"{track}:{x}-{y}"
        if td is not None and td.shared:
            return f"{a}-{b}"  # 全局共享键：跨轨道互斥
        return f"{track}:{a}-{b}"

    def used_movers(self) -> list:
        """静态扫描全部主路线与并行子路线里 step.move 引用的移动体名（保序去重）。"""
        names: list = []
        seen: set = set()

        def _scan(route):
            for st in route:
                if st.move:
                    m = st.move["mover"]
                    if m not in seen:
                        seen.add(m)
                        names.append(m)

        for route in self.routes.values():
            _scan(route)
        for subs in self.parallel.values():
            for sub in subs.values():
                _scan(sub)
        # 移动体池成员也注册（轨道段/移动体占用），池名本身不注册为 mover
        for members in self.mover_pools.values():
            for m in members:
                if m not in seen:
                    seen.add(m)
                    names.append(m)
        return names

    def full_capacity_registry(self) -> dict[str, int]:
        """全量容量注册表：普通资源 → 用到的移动体(cap1) → 其轨道各段(cap1)。

        键序即全局锁序（普通资源在前，移动体次之，段最后）——供资源建立、监控、报表、
        站位动画通道。段/移动体由此自动进入报表与动画。
        """
        caps = self.scenario.build_resource_capacities()
        for name in self.used_movers():
            mv = self.movers.get(name)
            if mv is None:  # 未定义移动体由 _validate_moves 报清晰错误，这里跳过
                continue
            # 移动体是**实体**：同名的内置容量池（如 `gantry_cranes` 产出的 `gantry`）
            # 不能把它压成 0。xx 布局的龙门吊 id 就叫 `gantry`，而 scenario 里
            # `gantry_cranes = 0`（实体由 movers 建模，不走内置池）—— 用 setdefault
            # 会保留 0，资源不创建，move 时 `resources['gantry']` 直接 KeyError。
            if int(caps.get(name, 0)) < 1:
                caps[name] = 1
            for a, b, _l in self.track_forward_edges(mv.track):
                caps.setdefault(self.segment_key(mv.track, a, b), 1)
        # 空台座可被搬到别的线（`empty_by_gantry`）：目标线的轨道段也必须注册，
        # 否则共享池里那台台座搬到一条"本线没有台座"的轨时，段资源会 KeyError。
        # 只在新模型配置里发生；老配置没有这个键，资源表逐字节不变。
        if any(st.move.get("empty_by_gantry")
               for route in self.routes.values() for st in route):
            for tname in self.tracks:
                for a, b, _l in self.track_forward_edges(tname):
                    caps.setdefault(self.segment_key(tname, a, b), 1)
        # 移动体池：容量 = 成员数（move 引用池名时先在此排队/派工）
        for pname, members in self.mover_pools.items():
            caps[pname] = len(members)
        return caps

    # ------------------------------------------------------------------
    @classmethod
    def from_toml(cls, path) -> "RunConfig":
        """从单文件加载 RunConfig（合并模板：[scenario] + [[routes.…]] + [[demand]]）。"""
        raw = _load_toml(path)
        return cls(scenario=_parse_scenario(raw),
                   routes=_parse_routes(raw),
                   demand=_parse_demand(raw),
                   parallel=_parse_parallel(raw),
                   tracks=_parse_tracks(raw),
                   movers=_parse_movers(raw),
                   mover_pools=_parse_mover_pools(raw),
                   lines=_parse_lines(raw),
                   beam_types=_parse_beam_types(raw),
                   artifacts=_parse_artifacts(raw))

    @classmethod
    def from_toml_split(
        cls,
        scenario_path=None,
        process_path=None,
        demand_path=None,
    ) -> "RunConfig":
        """从三个独立配置文件加载：
        scenario 文件=[scenario]资源/行为；process 文件=[[routes.…]]工序链；
        demand 文件=[[demand]]梁数与架梁计划（可选 [install] 节提供节奏）。"""
        scenario = _parse_scenario(_load_toml(scenario_path)) if scenario_path else ScenarioParams()
        raw_process = _load_toml(process_path) if process_path else {}
        routes = _parse_routes(raw_process) if process_path else DEFAULT_ROUTES
        parallel = _parse_parallel(raw_process) if process_path else {}
        tracks = _parse_tracks(raw_process) if process_path else {}
        movers = _parse_movers(raw_process) if process_path else {}
        mover_pools = _parse_mover_pools(raw_process) if process_path else {}
        lines = _parse_lines(raw_process) if process_path else {}
        artifacts = _parse_artifacts(raw_process) if process_path else {}
        raw_demand = _load_toml(demand_path) if demand_path else {}
        demand = (_parse_demand(raw_demand, required=True)
                  if demand_path else DEFAULT_DEMAND)
        beam_types = _parse_beam_types(raw_demand) if demand_path else {}

        if demand_path:
            rhythm = _parse_install_rhythm(raw_demand)
            if rhythm:
                scenario = scenario.override(
                    install_start=rhythm[0], install_per_day=rhythm[1])
        return cls(scenario=scenario, routes=routes, demand=demand, parallel=parallel,
                   tracks=tracks, movers=movers, mover_pools=mover_pools,
                   lines=lines, beam_types=beam_types, artifacts=artifacts)

    def to_toml(self, path) -> None:
        """把当前配置导出为**合并** TOML 模板（三节一体，可回读）。"""
        blocks = [
            "# 梁场仿真配置-合并模板（分割视图见 scenario.toml / process.toml / demand.toml）\n",
            *_build_scenario_lines(self.scenario, include_install=True),
            *_build_demand_lines(self.demand),
            *_build_beam_types_lines(self.beam_types),
            *_build_routes_lines(self.routes),
            *_build_parallel_lines(self.parallel),
            *_build_artifacts_lines(self.artifacts),
            *_build_lines_lines(self.lines),
            *_build_tracks_lines(self.tracks),
            *_build_movers_lines(self.movers),
            *_build_mover_pools_lines(self.mover_pools),
        ]
        with open(path, "w", encoding="utf-8") as f:
            f.write("\n".join(blocks))

    def to_toml_split(self, out_dir: Union[str, "os.PathLike[str]"]) -> list[str]:
        """把当前配置拆成三个独立模板文件：

        - 资源/行为：scenario.toml（[scenario]，含台座/模板等容量）
        - 工序流程：process.toml（[[routes.…]]，不含 [scenario]）
        - 梁数+架梁计划：demand.toml（[[demand]] 与可选 [install] 节奏段）
        """
        out = Path(out_dir)
        out.mkdir(parents=True, exist_ok=True)

        def _write(name: str, lines: list[str]) -> None:
            (out / name).write_text("\n".join(lines), encoding="utf-8")

        _write("scenario.toml",
               ["# 资源数量与行为/统计参数",
                *_build_scenario_lines(self.scenario, include_install=False)])
        _write("process.toml", ["# 施工工序流程（工序链，可增删/调序步骤）",
                                *_build_routes_lines(self.routes),
                                *_build_parallel_lines(self.parallel),
                                *_build_artifacts_lines(self.artifacts),
                                *_build_lines_lines(self.lines),
                                *_build_tracks_lines(self.tracks),
                                *_build_movers_lines(self.movers),
                                *_build_mover_pools_lines(self.mover_pools)])
        if self.scenario.install_start is not None:
            # 已有架梁节奏 → 不显示注释示例，直接写活跃 [install] 节
            demand_lines = _build_demand_lines(self.demand, example_install=False)
            demand_lines += ["", "# ---- 架梁节奏（已设置，改这里即可）----",
                             *_build_install_section(self.scenario)]
        else:
            demand_lines = _build_demand_lines(self.demand, example_install=True)
        demand_lines += _build_beam_types_lines(self.beam_types)
        _write("demand.toml", demand_lines)
        return [str(out / "scenario.toml"), str(out / "process.toml"), str(out / "demand.toml")]


# --------------------------------------------------------------------------
# TOML 解析辅助（三个独立配置文件与合并文件共用同一套段解析）
# --------------------------------------------------------------------------

def _load_toml(path) -> dict:
    with open(path, "rb") as f:
        return tomllib.load(f)


def _parse_scenario(raw: dict) -> ScenarioParams:
    s = dict(raw.get("scenario") or {})
    rel_in = s.pop("reliability", None) or {}
    reliability = {k: (float(v[0]), float(v[1])) for k, v in rel_in.items()}
    extra = s.pop("resources", None) or {}
    extra_resources = {k: int(v) for k, v in extra.items()}
    labels = s.pop("resource_labels", None) or {}
    resource_labels = {str(k): str(v) for k, v in labels.items()}
    short = s.pop("resource_labels_short", None) or {}
    resource_labels_short = {str(k): str(v) for k, v in short.items()}

    valid = (set(ScenarioParams.__dataclass_fields__)
             - {"reliability", "extra_resources",
                "resource_labels", "resource_labels_short"})
    unknown = set(s) - valid
    if unknown:
        raise ValueError(
            f"scenario 存在未知字段 {sorted(unknown)}。"
            f"若想新增自定义资源，请写在 [scenario.resources] 段：\n"
            f"    [scenario.resources]\n"
            f"    curing_shed = 2\n"
            f"（键名 = process.toml 工序里 acquire/hold/release 使用的资源代号）"
        )
    return ScenarioParams(**{**s, "reliability": reliability,
                             "extra_resources": extra_resources,
                             "resource_labels": resource_labels,
                             "resource_labels_short": resource_labels_short})


def _parse_artifacts(raw: dict) -> dict:
    """[artifacts.<key>] label/kind —— 多产出物的显示名与类别。"""
    out: dict = {}
    arts = raw.get("artifacts")
    if not isinstance(arts, dict):
        return out
    for key, d in arts.items():
        k = str(key).strip()
        if k == "":
            continue
        if isinstance(d, dict):
            out[k] = {
                "label": str(d.get("label", k)),
                "kind": str(d.get("kind", "product")),
            }
        else:
            out[k] = {"label": k, "kind": "product"}
    return out


def _parse_routes(raw: dict) -> dict:
    if not raw.get("routes"):
        return DEFAULT_ROUTES
    routes: dict = {}
    for typ, steps in raw["routes"].items():
        route = []
        for st in steps:
            par = tuple(st.get("parallel", []))
            if par:  # 并行步：无时长/资源字段，只声明子路线名
                route.append(StepDef(st["name"], 0.0, parallel=par,
                                     produces=bool(st.get("produces", False)),
                                     hand_off=tuple(st.get("hand_off", [])),
                                     hand_off_bound=tuple(st.get("hand_off_bound", []))))
                continue
            if st.get("move"):  # 纯移动步
                route.append(StepDef(st["name"], 0.0, move=dict(st["move"]),
                                     produces=bool(st.get("produces", False)),
                                     hand_off=tuple(st.get("hand_off", [])),
                                     hand_off_bound=tuple(st.get("hand_off_bound", [])),
                                     load=str(st.get("load", ""))))
                continue
            pt = st["process_time"]
            proc = Triangle(float(pt[0]), float(pt[1]), float(pt[2])) \
                if isinstance(pt, list) else float(pt)
            route.append(StepDef(
                st["name"], proc,
                acquire=tuple(st.get("acquire", [])),
                hold=tuple(st.get("hold", [])),
                release=tuple(st.get("release", [])),
                release_at=st.get("release_at", "end"),
                wait_until=st.get("wait_until", ""),
                    wait_free=st.get("wait_free", ""),
                at=st.get("at", ""),
                release_bound=bool(st.get("release_bound", False)),
                release_slot=bool(st.get("release_slot", False)),
                release_slots=tuple(st.get("release_slots", [])),
                produces=bool(st.get("produces", False)),
                hand_off=tuple(st.get("hand_off", [])),
                hand_off_bound=tuple(st.get("hand_off_bound", [])),
                load=str(st.get("load", "")),
                produces_loads=tuple(st.get("produces_loads", [])),
                consumes_loads=tuple(st.get("consumes_loads", [])),
            ))
        routes[typ] = tuple(route)
    return routes


def _parse_parallel(raw: dict) -> dict:
    """解析 [[parallel.梁型.子名]] 并行子路线表。"""
    if not raw.get("parallel"):
        return {}
    out: dict = {}
    for typ, subs in raw["parallel"].items():
        out[typ] = {}
        for subname, steps in subs.items():
            route = []
            for st in steps:
                if st.get("move"):
                    route.append(StepDef(st["name"], 0.0, move=dict(st["move"]),
                                         produces=bool(st.get("produces", False)),
                                         hand_off=tuple(st.get("hand_off", [])),
                                         hand_off_bound=tuple(st.get("hand_off_bound", [])),
                                         load=str(st.get("load", ""))))
                    continue
                pt = st["process_time"]
                proc = Triangle(float(pt[0]), float(pt[1]), float(pt[2])) \
                    if isinstance(pt, list) else float(pt)
                route.append(StepDef(
                    st["name"], proc,
                    acquire=tuple(st.get("acquire", [])),
                    hold=tuple(st.get("hold", [])),
                    release=tuple(st.get("release", [])),
                    release_at=st.get("release_at", "end"),
                    wait_until=st.get("wait_until", ""),
                    wait_free=st.get("wait_free", ""),
                    at=st.get("at", ""),
                    release_bound=bool(st.get("release_bound", False)),
                    release_slot=bool(st.get("release_slot", False)),
                    release_slots=tuple(st.get("release_slots", [])),
                    produces=bool(st.get("produces", False)),
                    hand_off=tuple(st.get("hand_off", [])),
                    hand_off_bound=tuple(st.get("hand_off_bound", [])),
                    load=str(st.get("load", "")),
                    produces_loads=tuple(st.get("produces_loads", [])),
                    consumes_loads=tuple(st.get("consumes_loads", [])),
                ))
            out[typ][subname] = tuple(route)
    return out


def _parse_tracks(raw: dict) -> dict:
    if not raw.get("tracks"):
        return {}
    out: dict = {}
    for name, td in raw["tracks"].items():
        out[name] = TrackDef(
            kind=td.get("kind", "ring"),
            positions=tuple(td.get("positions", [])),
            edges={str(k): float(v) for k, v in (td.get("edges") or {}).items()},
            shared=bool(td.get("shared", False)),
        )
    return out


def _parse_movers(raw: dict) -> dict:
    if not raw.get("movers"):
        return {}
    return {name: MoverDef(track=md["track"], start=md["start"],
                           speed=float(md["speed"]),
                           length_m=float(md.get("length_m", 0.0)))
            for name, md in raw["movers"].items()}


def _parse_mover_pools(raw: dict) -> dict[str, tuple[str, ...]]:
    """[mover_pools.X] movers=[...] → {池名: (成员移动体名,...)}"""
    pools = raw.get("mover_pools")
    if not pools:
        return {}
    out: dict[str, tuple[str, ...]] = {}
    for name, tbl in pools.items():
        if not isinstance(tbl, dict):
            raise ValueError(f"mover_pools.{name}: 需为表（movers=[...]）")
        members = tbl.get("movers") or []
        if not isinstance(members, (list, tuple)) or not members:
            raise ValueError(f"mover_pools.{name}: movers 必须是非空列表")
        out[str(name)] = tuple(str(m) for m in members)
    return out


def _parse_lines(raw: dict) -> dict[str, LineDef]:
    """[lines.<line_id>] → LineDef。缺省返回 {}（旧配置没有这一节）。"""
    tbl = raw.get("lines")
    if not tbl:
        return {}
    out: dict[str, LineDef] = {}
    for lid, d in tbl.items():
        if not isinstance(d, dict):
            raise ValueError(f"[lines.{lid}] 需为表")
        out[str(lid)] = LineDef(
            line_id=str(lid),
            zone=str(d.get("zone", "")),
            kind=str(d.get("kind", "flexible_ring")),
            display_name=str(d.get("display_name", "")),
            pallets=int(d.get("pallets", 0)),
            template=str(d.get("template", "")),
            length_m=float(d.get("length_m", 0.0)),
            section=str(d.get("section", "")).strip(),
            molds=tuple(str(x) for x in (d.get("molds") or ())),
            form_specs={str(k): dict(v) for k, v in (d.get("form_specs") or {}).items()
                        if isinstance(v, dict)},
            pallet_pool=str(d.get("pallet_pool", "")),
            gantry_pool=str(d.get("gantry_pool", "")),
            stations=tuple(str(x) for x in (d.get("stations") or [])),
            storage=tuple(str(x) for x in (d.get("storage") or [])),
            truck=tuple(str(x) for x in (d.get("truck") or [])),
        )
    return out


def _parse_beam_types(raw: dict) -> dict[str, BeamTypeDef]:
    """[[beam_types]] → {key: BeamTypeDef}。缺省返回 {}（旧需求没有类型表）。"""
    arr = raw.get("beam_types")
    if not arr:
        return {}
    out: dict[str, BeamTypeDef] = {}
    for d in arr:
        if not isinstance(d, dict):
            raise ValueError("[[beam_types]] 需为表数组")
        key = str(d.get("key", "")).strip()
        if not key:
            raise ValueError("[[beam_types]] 缺 key")
        if key in out:
            raise ValueError(f"[[beam_types]] 重复 key {key!r}")
        due = d.get("due_h")
        out[key] = BeamTypeDef(
            key=key,
            label=str(d.get("label", "")),
            line=str(d.get("line", "")),
            zone=str(d.get("zone", "")),
            kind=str(d.get("kind", "flexible_ring")),
            length_m=float(d.get("length_m", 0.0)),
            section=str(d.get("section", "")).strip(),
            mold=str(d.get("mold", "")).strip(),
            qty=int(d.get("qty", 0)),
            qty_raw=float(d.get("qty_raw", d.get("qty", 0))),
            rate_per_month=float(d.get("rate_per_month", 0.0)),
            months=float(d.get("months", 0.0)),
            start_month=float(d.get("start_month", 0.0)),
            release_time_h=float(d.get("release_time_h", 0.0)),
            due_h=None if due is None else float(due),
            route_template=str(d.get("route_template", d.get("kind", ""))),
            template=str(d.get("template", "")),
            source=str(d.get("source", "")),
        )
    return out


def _parse_demand(raw: dict, *, required: bool = False) -> tuple:
    if not raw.get("demand"):
        if required:
            raise ValueError(
                "需求文件里没有 [[demand]] —— 拒绝回落到默认的 20×B32 + 10×T24。\n"
                "如果这是一份空计划，请显式删掉需求文件；否则补上至少一条 [[demand]]。\n"
                "（空需求静默回落是历史坑：看着跑通、数字却是默认需求。）")
        return DEFAULT_DEMAND
    from .data import BeamDemand, BeamItem, expand_demand

    segments: list[tuple[str, object]] = []
    for d in raw["demand"]:
        if d.get("beam_id", "").strip():
            segments.append(("s", BeamItem(
                beam_id=d["beam_id"].strip(),
                beam_type=d["beam_type"],
                release_time=float(d.get("release_time", 0.0)),
                due_h=None if d.get("due_h") is None else float(d["due_h"]),
                install_h=None if d.get("install_h") is None else float(d["install_h"]),
            )))
        else:
            segments.append(("g", BeamDemand(
                beam_type=d["beam_type"],
                qty=int(d.get("qty", 1)),
                release_time=float(d.get("release_time", 0.0)),
                due_h=None if d.get("due_h") is None else float(d["due_h"]),
                install_h=None if d.get("install_h") is None else float(d["install_h"]),
            )))
    groups = [seg for kind, seg in segments if kind == "g"]
    expanded = list(expand_demand(groups))
    parsed: list[BeamItem] = []
    gi = 0
    for kind, val in segments:
        if kind == "s":
            parsed.append(val)  # type: ignore[arg-type]
        else:
            n = val.qty  # type: ignore[attr-defined]
            parsed.extend(expanded[gi:gi + n])
            gi += n
    return tuple(parsed)


def _parse_install_rhythm(raw: dict):
    inst = raw.get("install")
    if not inst:
        return None
    return (float(inst["start_h"]), float(inst["per_day"]))


# --------------------------------------------------------------------------
# TOML 生成辅助
# --------------------------------------------------------------------------

def _build_install_section(s: ScenarioParams) -> list[str]:
    return [
        "[install]  # 架梁节奏：从 start_h 起每天放行 per_day 片（覆盖未指定 install_h 的梁）",
        f"start_h = {s.install_start!r}",
        f"per_day = {s.install_per_day!r}",
    ]


_SCENARIO_COMMENTS: dict[str, str] = {
    "name": "方案名（报表标题里显示；随便起）",
    "rebar_stations": "钢筋加工区工位数：同时可绑扎几个钢筋笼",
    "beds": "制梁台座数【常为瓶颈】：每片梁占台座 = 模板安装+浇筑+养护+拆模",
    "form_sets": "模板套数：台座占用期间配套占一套模板；数太少模板会比台座更卡",
    "concrete_placers": "混凝土浇筑工位数：同时可浇筑几片梁",
    "tension_jacks": "张拉设备数（初张拉/终张拉合并为一个工序）",
    "grout_machines": "压浆设备数",
    "gantry_cranes": "龙门吊/提梁机数（移梁、装车共用）",
    "storage_capacity": "存梁台位数【决定存梁缓冲】：梁在此等到架梁时刻才放行",
    "truck_out": "true=装车运出；false=不装车（梁留在存梁区，存梁位不释放）",
    "completion_event": "完工口径：'storage'=移梁完成（进存梁区） / 'ship'=装车完成",
    "dispatch": "资源派工规则：'fcfs'=先到先做（默认，兼容旧行为）；'edd'=按架梁紧急度在线派工，install_h 越早越优先（无 install_h 用 due_h）",
    "pallet_return_mode": "台座回程模型：''/'gantry_parking'=停车区（旧）；'line_buffer'=线上循环+返回轨缓冲",
    "horizon": "统计窗口(小时)；None(留空)=按本次完工时间",
    "seed": "随机种子：固定后结果逐次可复现（不同作业用不同值）",
    "replications": "随机复现次数：求结论用 20~30，预览 3~5",
    "collect_detail": "记录每片梁每步明细（甘特图/JSON 需要）；省内存可设 false",
    "debug": "模型不变量断言，建议保持 true（出错信息更明确）",
}

def _build_scenario_lines(s: ScenarioParams, include_install: bool) -> list[str]:
    L = ["", "[scenario]", "# ---- 资源数量（改下面数字即可调整规模） ----"]
    for k, v in asdict(s).items():
        if k == "reliability":
            L.append("\n# ---- 可靠性故障（可选）：{资源键: [平均无故障小时, 平均修复小时]} ----")
            L.append("# 启用后该资源会随机停机，进行中的工序不打断")
            continue
        if k == "extra_resources":
            if s.extra_resources:
                L.append("# ---- 自定义资源：键名=工序里 acquire/hold/release 的代号 ----")
                for rk, rv in s.extra_resources.items():
                    L.append(f"resources.{rk} = {rv}")
            else:
                L.append("# ---- 自定义资源（可选）：内置 8 类之外的资源写这里，无需改代码 ----")
                L.append("# 例：cure 步占用蒸汽养护棚 → 去掉下面两行的 # 生效，")
                L.append("#     process.toml 里 cure 的 acquire=['curing_shed']")
                L.append("# resources.curing_shed = 2")
            continue
        if k in ("resource_labels", "resource_labels_short"):
            if k == "resource_labels" and s.resource_labels:
                L.append("\n# ---- 自定义资源中文名（可选）：报表/图例/行标签显示 ----")
                for rk, rv in s.resource_labels.items():
                    L.append(f"resource_labels.{rk} = {rv!r}")
            if k == "resource_labels_short" and s.resource_labels_short:
                L.append("# ---- 自定义资源简称（可选）：站位动画方框内用，宜短 ----")
                for rk, rv in s.resource_labels_short.items():
                    L.append(f"resource_labels_short.{rk} = {rv!r}")
            continue
        if k in ("install_start", "install_per_day"):
            if include_install:
                L.append(f"# {k} = {v!r}   # 架梁节奏：也可直接写在 demand.toml 的 [install] 节")
            continue
        # 分区小标题
        if k == "truck_out":
            L.append("\n# ---- 行为开关 ----")
        elif k == "horizon":
            L.append("\n# ---- 统计参数 ----")
        # 新手注释
        tip = _SCENARIO_COMMENTS.get(k)
        if tip:
            L.append(f"# {k}：{tip}")
        if isinstance(v, bool):
            L.append(f"{k} = {'true' if v else 'false'}")
        elif v is None:
            L.append(f"#{k} = 0.0")
        else:
            L.append(f"{k} = {v!r}")
    if s.reliability:
        L.append("\n[scenario.reliability]")
        for k, (mtbf, mttr) in s.reliability.items():
            L.append(f"{k} = [{mtbf!r}, {mttr!r}]")
    return L


def _build_demand_lines(demand, example_install: bool = False) -> list[str]:
    groups: dict = {}
    for it in demand:
        groups.setdefault((it.beam_type, it.release_time, it.due_h, it.install_h), []).append(it)
    L = [
        "",
        "# ============================================================",
        "# 梁数与架梁计划",
        "# 下面每个 [[demand]] 块 = 一批梁。常用写法（批量）：",
        "#   beam_type   = 梁型，必须和 process.toml 中的 [[routes.梁型]] 对应",
        "#                 （内置：B32=32m箱梁 T24=24mT梁，可自行改名/增删）",
        "#   qty         = 这一批几片梁；不写 beam_id 时自动编号 B32-001、B32-002…",
        "#   release_time= 最早可开工时间(小时)。0=一开始就全力生产；",
        "#                 想分批进场就分多个块写 24 / 48 …",
        "#   due_h       = 自定工期截止(小时)，到点未产成记'逾期'；不填=不考核",
        "#   install_h   = 架梁/放行时刻(小时)：梁在存梁区等到此刻才被拉走安装；",
        "#                 不填=交给 [install] 节奏自动排；再没有=移梁后立即放行",
        "# 要逐片单独指定：把 qty 换成 beam_id 即可（优先级高于批量编号）",
        "# ============================================================",
    ]

    def _due_line(due):
        if due is None:
            return "# due_h = 720.0   # 不填=不考核（缺省即 None）"
        return f"due_h = {due!r}   # = {due / 24:g} 天到期"

    def _install_line(inst):
        if inst is None:
            return "# install_h = 1000.0   # 不填=由底部 [install] 节奏排（缺省即 None）"
        return f"install_h = {inst!r}   # 第 {inst / 24:g} 天架梁"

    for (typ, rel, _due, _inst), items in groups.items():
        auto = all(it.beam_id == f"{typ}-{i:03d}" for i, it in enumerate(items, 1))
        if auto:
            L += ["", "[[demand]]",
                  f"beam_type = {typ!r}", f"qty = {len(items)}",
                  f"release_time = {rel!r}   # 第 {rel / 24:g} 天起可开工",
                  _due_line(_due), _install_line(_inst)]
        else:
            for it in items:
                L += ["", "[[demand]]",
                      f"beam_id = {it.beam_id!r}", f"beam_type = {it.beam_type!r}",
                      f"release_time = {it.release_time!r}   # 第 {it.release_time / 24:g} 天起可开工",
                      _due_line(it.due_h), _install_line(it.install_h)]
    if example_install:
        L += ["",
              "# 架梁节奏（可选）：把下面三行首的 # 去掉即启用 ——",
              "# 从 start_h 起，每 24/per_day 小时放行一片（自动给没写 install_h 的梁排）",
              "# [install]",
              "# start_h = 240.0",
              "# per_day = 1.0",
              ""]
    return L


def _build_routes_lines(routes) -> list[str]:
    L = ["",
         "# ============================================================",
         "# 施工工序流程：每片梁按【从上到下的顺序】把下面每个 [[routes.梁型]] 块走一遍",
         "#",
         "#  改顺序   = 把整个块上下挪动",
         "#  删工序   = 整块删除",
         "#  加工序   = 复制一块改名、填好时长和资源即可（工序链数据驱动，无需改代码）",
         "#",
         "# 每块的字段含义：",
         "#   name         = 工序名（自取；甘特图/报表用）",
         "#   process_time = 时长(小时)：数组=三角分布[最乐观, 最可能, 最悲观]；单个数=固定时长",
         "#   acquire      = 本步要『新占用』的资源（已占用的自动跳过）",
         "#   hold         = 本步新占用的、要『延续到后续步骤』的资源（必须 ⊆ acquire）",
         "#   release      = 本步要『归还』的已占资源（在更早的步 acquire/hold 过）",
         "#   release_at   = 'end' 本步做完才释放（默认）/ 'start' 开始前先释放再占用",
         "#   wait_until   = 'install' 本步等待到该梁架梁时刻才结束（存梁缓冲，别删）",
         "#   at           = 本步开工时（资源到手后）把被搬运物放到这个轨道节点上（如 at = 'jigs'",
         "#                  表示骨架此刻在胎架上）；一直有效到下一步把它搬走",
         "#",
         "# ★ 资源释放的两套机制（别搞混）：",
         "#   ① 自动释放：本步『新获取』但没写进 hold 的资源 → 步结束自动归还（一次性使用）",
         "#      （例：pour 的 concrete_placer、move 里的 gantry 都是用完即还）",
         "#   ② 显式释放：用 release 归还『之前持有』的资源；release=[] 表示本步不归还",
         "#   —— 从前面步继承持有的资源（hold 延续下来的）【不写 release 就一直占着】",
         "#",
         "# 一句话：新拿的想留着 → 写进 hold；之前占的要还 → 写 release。",
         "#",
         "# 资源代号：rebar_station 钢筋加工区 | bed 制梁台座 | form 模板",
         "#           concrete_placer 浇筑工位 | tension_jack 张拉 | grout_machine 压浆",
         "#           gantry 龙门吊 | storage 存梁台位",
         "# ============================================================"]
    for typ, route in routes.items():
        L += ["", f"# ---- 梁型 {typ} 的工序链 ----"]
        for st in route:
            if st.parallel:
                L += [f"[[routes.{typ}]]", f'name = {st.name!r}',
                      "process_time = 0",
                      f"parallel = {list(st.parallel)!r}"]
                if st.hand_off:
                    L.append(f"hand_off = {list(st.hand_off)!r}")
                if st.hand_off_bound:
                    L.append(f"hand_off_bound = {list(st.hand_off_bound)!r}")
                L.append("")
                continue
            if st.move:
                L += [f"[[routes.{typ}]]", f'name = {st.name!r}',
                      "process_time = 0",
                      f"move = {{ {_move_body(st.move)} }}"]
                if st.load:
                    L.append(f"load = {st.load!r}")
                if st.produces:
                    L.append("produces = true")
                L.append("")
                continue
            pt = (
                f"[{st.process_time.low!r}, {st.process_time.mode!r}, {st.process_time.high!r}]"
                if isinstance(st.process_time, Triangle) else repr(float(st.process_time))
            )
            L += [f"[[routes.{typ}]]", f'name = {st.name!r}', f"process_time = {pt}",
                  f"acquire = {list(st.acquire)!r}", f"hold = {list(st.hold)!r}",
                  f"release = {list(st.release)!r}", f"release_at = {st.release_at!r}"]
            if st.at:
                L.append(f"at = {st.at!r}")
            if st.release_bound:
                L.append("release_bound = true")
            if st.release_slot:
                L.append("release_slot = true")
            if st.release_slots:
                L.append(f"release_slots = {list(st.release_slots)!r}")
            if st.wait_until:
                L.append(f"wait_until = {st.wait_until!r}")
            if st.wait_free:
                L.append(f"wait_free = {st.wait_free!r}")
            if st.load:
                L.append(f"load = {st.load!r}")
            if st.produces_loads:
                L.append(f"produces_loads = {list(st.produces_loads)!r}")
            if st.consumes_loads:
                L.append(f"consumes_loads = {list(st.consumes_loads)!r}")
            if st.produces:
                L.append("produces = true")
            L.append("")
    return L


def _move_body(move: dict) -> str:
    """move 行内表的正文：mover, from?, to|to_bound, from_bound?, bind?, occupy?,
    empty_by_gantry?（键序固定）。"""
    parts = [f"mover = {move['mover']!r}"]
    if "from" in move:
        parts.append(f"from = {move['from']!r}")
    if move.get("to_bound"):
        parts.append("to_bound = true")
    else:
        parts.append(f"to = {move['to']!r}")
    if move.get("from_bound"):
        parts.append("from_bound = true")
    if move.get("bind"):
        parts.append("bind = true")
    if move.get("occupy"):
        parts.append("occupy = true")
    if move.get("empty_by_gantry"):
        parts.append("empty_by_gantry = true")
    return ", ".join(parts)


def _build_parallel_lines(parallel) -> list[str]:
    if not parallel:
        return []
    L = ["",
         "# ============================================================",
         "# 并行子工序（fork/join）：主路线里 parallel=['a','b'] 的那一步会同时启动",
         "# 下面每个 [[parallel.梁型.子名]] 子路线；全部子路线完成才合拢进入下一步。",
         "# 子路线内每行字段含义与普通步相同（acquire/hold/release/release_at/wait_until）。",
         "# ============================================================"]
    for typ, subs in parallel.items():
        L += ["", f"# ---- 梁型 {typ} 的并行子路线 ----"]
        for subname, route in subs.items():
            for st in route:
                if st.move:
                    L += [f"[[parallel.{typ}.{subname}]]", f'name = {st.name!r}',
                          "process_time = 0",
                          f"move = {{ {_move_body(st.move)} }}"]
                    if st.load:
                        L.append(f"load = {st.load!r}")
                    L.append("")
                    continue
                pt = (
                    f"[{st.process_time.low!r}, {st.process_time.mode!r}, {st.process_time.high!r}]"
                    if isinstance(st.process_time, Triangle) else repr(float(st.process_time))
                )
                L += [f"[[parallel.{typ}.{subname}]]", f'name = {st.name!r}',
                      f"process_time = {pt}",
                      f"acquire = {list(st.acquire)!r}", f"hold = {list(st.hold)!r}",
                      f"release = {list(st.release)!r}", f"release_at = {st.release_at!r}"]
                if st.at:
                    L.append(f"at = {st.at!r}")
                if st.load:
                    L.append(f"load = {st.load!r}")
                if st.produces_loads:
                    L.append(f"produces_loads = {list(st.produces_loads)!r}")
                if st.consumes_loads:
                    L.append(f"consumes_loads = {list(st.consumes_loads)!r}")
                if st.release_bound:
                    L.append("release_bound = true")
                if st.release_slot:
                    L.append("release_slot = true")
                if st.release_slots:
                    L.append(f"release_slots = {list(st.release_slots)!r}")
                if st.wait_until:
                    L.append(f"wait_until = {st.wait_until!r}")
                if st.wait_free:
                    L.append(f"wait_free = {st.wait_free!r}")
                if st.produces:
                    L.append("produces = true")
                L.append("")
    return L


def _build_artifacts_lines(artifacts) -> list[str]:
    """[artifacts.<key>] label/kind：多产出物的显示名，回放读它画标签。"""
    if not artifacts:
        return []
    L = ["", "# ---- 多产出物类型（回放显示名；空=老配置只有主梁） ----"]
    for key, d in artifacts.items():
        L += [f"[artifacts.{str(key)!r}]",
              f"label = {str(d.get('label', key))!r}",
              f"kind = {str(d.get('kind', 'product'))!r}"]
    return L


def _build_lines_lines(lines) -> list[str]:
    """[lines.<id>]：产线的静态身份与名下工位（校验/报表用）。"""
    if not lines:
        return []
    L = ["", "# ---- 产线归属（校验/报表用；引擎调度仍按池与轨道） ----"]
    for lid, ln in lines.items():
        L += [f"[lines.{lid}]", f"zone = {ln.zone!r}", f"kind = {ln.kind!r}",
              f"display_name = {ln.display_name!r}", f"pallets = {ln.pallets}",
              f"template = {ln.template!r}"]
        if ln.length_m > 0.0:
            L.append(f"length_m = {ln.length_m!r}")
        if ln.section:
            L.append(f"section = {ln.section!r}")
        if ln.molds:
            L.append(f"molds = {list(ln.molds)!r}")
        L += [f"pallet_pool = {ln.pallet_pool!r}",
              f"gantry_pool = {ln.gantry_pool!r}",
              f"stations = {list(ln.stations)!r}",
              f"storage = {list(ln.storage)!r}",
              f"truck = {list(ln.truck)!r}"]
        for sid, sp in ln.form_specs.items():
            L.append("")
            L.append(f"[lines.{lid}.form_specs.{sid}]")
            if float(sp.get("length_m", 0.0)) > 0.0:
                L.append(f"length_m = {float(sp['length_m'])!r}")
            if str(sp.get("section", "")):
                L.append(f"section = {str(sp['section'])!r}")
            if str(sp.get("mold", "")):
                L.append(f"mold = {str(sp['mold'])!r}")
        L.append("")
    return L


def _build_beam_types_lines(types) -> list[str]:
    """[[beam_types]]：每个生产阶段一条。key 必须对应一条 [[routes.key]]。"""
    if not types:
        return []
    L = ["", "# ---- 梁型/生产阶段（每段一条，key 对应 [[routes.key]]） ----"]
    for t in types.values():
        L += ["", "[[beam_types]]", f"key = {t.key!r}", f"label = {t.label!r}",
              f"line = {t.line!r}", f"zone = {t.zone!r}", f"kind = {t.kind!r}"]
        if t.length_m > 0.0:
            L.append(f"length_m = {t.length_m!r}")
        if t.section:
            L.append(f"section = {t.section!r}")
        if t.mold:
            L.append(f"mold = {t.mold!r}")
        L += [f"qty = {t.qty}", f"qty_raw = {t.qty_raw!r}",
              f"rate_per_month = {t.rate_per_month!r}",
              f"months = {t.months!r}", f"start_month = {t.start_month!r}",
              f"release_time_h = {t.release_time_h!r}"]
        if t.due_h is not None:
            L.append(f"due_h = {t.due_h!r}")
        L += [f"route_template = {t.route_template!r}",
              f"template = {t.template!r}", f"source = {t.source!r}"]
    return L


def _build_tracks_lines(tracks) -> list[str]:
    if not tracks:
        return []
    L = ["",
         "# ---- 轨道（v1 仅环形 ring；positions 顺时针，末位连回首位的边长也要给） ----"]
    for name, td in tracks.items():
        L += [f"[tracks.{name}]", f"kind = {td.kind!r}",
              f"positions = {list(td.positions)!r}",
              "# 相邻边长度（米）"]
        for k, v in td.edges.items():
            L.append(f'edges.{k!r} = {float(v)}')
        if td.shared:
            L.append("shared = true   # 轨道段键全局共享（多轨同段互斥，供共用返回/横移轨）")
        L.append("")
    return L


def _build_movers_lines(movers) -> list[str]:
    if not movers:
        return []
    L = ["", "# ---- 轨道移动体（龙门吊/轨道小车等）----"]
    for name, md in movers.items():
        L += [f"[movers.{name}]", f"track = {md.track!r}",
              f"start = {md.start!r}", f"speed = {md.speed}   # 米/秒"]
        if float(getattr(md, "length_m", 0.0)) > 0.0:
            L.append(f"length_m = {float(md.length_m)}   # 台车沿轨长度（停车区动态占位）")
        L.append("")
    return L


def _build_mover_pools_lines(pools) -> list[str]:
    """移动体池：move 步引用池名时，运行时自动选一台空闲成员（优先停在取件点的）。"""
    if not pools:
        return []
    L = ["", "# ---- 移动体池：move 步可引用池名，运行时自动选一台空闲台车 ----"]
    for name, members in pools.items():
        L += [f"[mover_pools.{name}]", f"movers = {list(members)!r}", ""]
    return L


# 避免循环导入：BeamItem 在 data.py 中定义，DEFAULT_DEMAND 用它
from .data import BeamItem  # noqa: E402


def default_demand(**overrides: int) -> tuple[BeamItem, ...]:
    """生成默认需求计划（由 override 参数控制 B32/T24 数量），全部 0 时刻进场，
    统一的截止时间 due_h = 30 天。"""
    n_b32 = overrides.get("n_b32", 20)
    n_t24 = overrides.get("n_t24", 10)
    due_h = overrides.get("due_h", 30 * 24.0)
    items: list[BeamItem] = []
    for i in range(1, n_b32 + 1):
        items.append(BeamItem(f"B32-{i:03d}", "B32", release_time=0.0, due_h=due_h))
    for i in range(1, n_t24 + 1):
        items.append(BeamItem(f"T24-{i:03d}", "T24", release_time=0.0, due_h=due_h))
    return tuple(items)


DEFAULT_DEMAND: tuple[BeamItem, ...] = default_demand()