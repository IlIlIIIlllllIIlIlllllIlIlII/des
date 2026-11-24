"""多梁型 / 多工区 / 多产线的归属校验。

这一层**不改调度**：它只回答"这条链有没有越界用别的线/区的池和工位"。
之所以必须是硬错而不是告警：越界照样能跑、exit 0、报表照出，只是数字全错
（`godot/TODO.md` §33 记的同一形状）。
"""
from __future__ import annotations

from .config import BeamTypeDef, LineDef, RunConfig


class OwnershipError(ValueError):
    """归属表或路线越界。消息里必须点名梁型/产线/资源。"""


def _all_stations(cfg: RunConfig) -> set[str]:
    out: set[str] = set()
    for ln in cfg.lines.values():
        out.update(ln.stations)
        out.update(ln.storage)
        out.update(ln.truck)
    return out


def _node_exists(cfg: RunConfig, node: str) -> bool:
    for td in cfg.tracks.values():
        if node in td.positions:
            return True
    if node in cfg.movers:
        return True
    if node in cfg.scenario.extra_resources:
        return True
    return node in cfg.scenario.build_resource_capacities()


def _move_nodes(move: dict) -> list[str]:
    out: list[str] = []
    for key in ("from", "to"):
        v = move.get(key)
        if isinstance(v, (list, tuple)):
            out.extend(str(x) for x in v)
        elif v is not None:
            out.append(str(v))
    return out


def _line_of_key(key: str, line_ids: set[str]) -> str:
    """`jig_L08` / `rebar_crew_L08` → L08；不是这类键返回 ""。"""
    for prefix in ("jig_", "rebar_crew_"):
        if key.startswith(prefix):
            rest = key[len(prefix):]
            if rest in line_ids:
                return rest
    return ""


def _check_route(cfg: RunConfig, key: str, ln: LineDef, all_st: set[str],
                 line_ids: set[str]) -> list[str]:
    errs: list[str] = []
    route = cfg.routes.get(key, ())
    allowed_st = set(ln.stations) | set(ln.storage) | set(ln.truck)
    allowed_pools = {p for p in (ln.pallet_pool, ln.gantry_pool) if p}
    for step in route:
        if step.move:
            mv = str(step.move.get("mover", ""))
            if mv in cfg.mover_pools:
                if mv not in allowed_pools:
                    errs.append(
                        f"梁型 {key}.{step.name}: 用了不属于产线 {ln.line_id} 的池 {mv!r}"
                        f"（本线允许 {sorted(allowed_pools)}）")
            elif mv in cfg.movers:
                if not any(mv in cfg.mover_pools.get(p, ()) for p in allowed_pools):
                    errs.append(
                        f"梁型 {key}.{step.name}: 移动体 {mv!r} 不在本线的池里")
            else:
                errs.append(f"梁型 {key}.{step.name}: 移动体 {mv!r} 未定义")
            for n in _move_nodes(step.move):
                if n in all_st and n not in allowed_st:
                    errs.append(
                        f"梁型 {key}.{step.name}: 目标/取件点 {n!r} 不属于产线 {ln.line_id}")
        for k in step.acquire + step.hold + step.release:
            ks = str(k)
            owner = _line_of_key(ks, line_ids)
            if owner and owner != ln.line_id:
                errs.append(
                    f"梁型 {key}.{step.name}: 用了产线 {owner} 的资源 {ks!r}")
            if ks in ("jig", "rebar_crew") and cfg.beam_types:
                errs.append(
                    f"梁型 {key}.{step.name}: 多线模式不能用全局 {ks!r}，"
                    f"应使用 {ks}_{ln.line_id}")
            if ks in all_st and ks not in allowed_st:
                errs.append(
                    f"梁型 {key}.{step.name}: 占用了别线的工位 {ks!r}")
    return errs


def validate_ownership(cfg: RunConfig) -> None:
    errs: list[str] = []

    # 池：成员必须存在，且一个移动体只能属于一个池
    owner: dict[str, str] = {}
    for pname, members in cfg.mover_pools.items():
        for m in members:
            if m in owner:
                errs.append(
                    f"移动体 {m!r} 同时在池 {owner[m]!r} 与 {pname!r}（池容量会虚高）")
            owner[m] = pname
            if m not in cfg.movers:
                errs.append(f"池 {pname!r} 的成员 {m!r} 未定义")
        if not members:
            errs.append(f"池 {pname!r} 为空")

    for lid, ln in cfg.lines.items():
        if ln.line_id != lid:
            errs.append(f"产线键 {lid!r} 与 LineDef.line_id={ln.line_id!r} 不一致")
        for p in (ln.pallet_pool, ln.gantry_pool):
            if p and p not in cfg.mover_pools:
                errs.append(f"产线 {lid}: 池 {p!r} 未定义")
        for sid in (*ln.stations, *ln.storage, *ln.truck):
            if not _node_exists(cfg, sid):
                errs.append(f"产线 {lid}: 工位 {sid!r} 不在轨道/资源里")

    line_ids = set(cfg.lines)
    all_st = _all_stations(cfg)

    for key, t in cfg.beam_types.items():
        if not isinstance(t, BeamTypeDef):
            errs.append(f"梁型 {key!r} 不是 BeamTypeDef")
            continue
        if t.key != key:
            errs.append(f"梁型键 {key!r} 与 BeamTypeDef.key={t.key!r} 不一致")
        if t.line not in cfg.lines:
            errs.append(f"梁型 {key}: 产线 {t.line!r} 不存在")
            continue
        ln = cfg.lines[t.line]
        if t.zone and ln.zone and t.zone != ln.zone:
            errs.append(
                f"梁型 {key}: zone={t.zone!r} 与产线 {t.line} 的 zone={ln.zone!r} 不一致")
        if key not in cfg.routes:
            errs.append(f"梁型 {key}: 缺 [[routes.{key}]]")
            continue
        errs.extend(_check_route(cfg, key, ln, all_st, line_ids))

    for it in cfg.demand:
        if cfg.beam_types:
            if it.beam_type not in cfg.beam_types:
                errs.append(
                    f"需求梁型 {it.beam_type!r} 未在 [[beam_types]] 登记")
        elif it.beam_type not in cfg.routes:
            errs.append(
                f"需求梁型 {it.beam_type!r} 未在 [[routes.*]] 定义")

    if errs:
        raise OwnershipError("配置归属校验失败：\n- " + "\n- ".join(errs))
