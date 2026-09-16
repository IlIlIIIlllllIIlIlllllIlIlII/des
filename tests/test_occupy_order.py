"""占位与搬运的顺序（回放里"龙门吊吊着梁跑去才发现台座满"那个问题的回归）。

两条不变式，都从样例数据集的 trace 记录里查：

1. **占到了才动身**：目标工位（存梁位）的 `wait_served` 不晚于该梁移动体的
   第一段行程 —— 位置没到手就不该开过去。
2. **搬到了才算占用**：目标工位的 `occ_acquire` 不早于该梁移动体的最后一段行程 ——
   排队那几十小时归"等待"，不该算成"台座被占用"（否则利用率与回放格位都会提前亮）。

外加一条：`bind` 的移动（空车开过去接骨架，如 `pallet_to_form`）必须标成**空驶腿**
（trace v3 起是 `dh` 字段，不再是 `@空驶` 名字后缀）—— 回放据此不给空车上"载着梁"的颜色。
"""
from __future__ import annotations

from pathlib import Path

import pytest

from beamyard.config import RunConfig
from beamyard.model import SimulationEngine

_DEMO = Path(__file__).resolve().parents[1] / "config" / "raceway_demo"


@pytest.fixture(scope="module")
def demo():
    if not (_DEMO / "process.toml").exists():
        pytest.skip("样例数据集不在（config/raceway_demo）")
    cfg = RunConfig.from_toml_split(
        _DEMO / "scenario.toml", _DEMO / "process.toml", _DEMO / "demand.toml")
    return cfg, SimulationEngine(cfg).run_replication(0)


def test_target_reserved_before_mover_departs(demo):
    cfg, out = demo
    gantry_track = cfg.movers["g1"].track
    seg_prefix = gantry_track + ":"

    # 每片梁**每道工序**在龙门吊轨上的行程段时刻。
    # 必须按步名分组：龙门吊现在不止跑"存梁"这一趟（还有从胎架吊骨架那趟 hoist_cage），
    # 把全梁的段混在一起取 min，比的就成了"本梁最早那次龙门吊出动"，
    # 与"等存梁位"根本不是同一件事 —— 断言会假报失败。
    legs: dict[tuple[str, str], list[float]] = {}
    for o in out.occupancy:
        if o.resource.startswith(seg_prefix) and o.step is not None:
            legs.setdefault((o.beam_id, str(o.step)), []).append(o.start)
    # 每片梁占用存梁位的区间
    beds: dict[str, list] = {}
    for o in out.occupancy:
        if o.resource in ("sto1", "sto2", "sto3", "sto4"):
            beds.setdefault(o.beam_id, []).append(o)

    checked = 0
    for w in out.waits:
        if w.resource not in ("sto1", "sto2", "sto3", "sto4") or w.t_acquire is None:
            continue
        seg = legs.get((w.beam_id, str(w.step)))
        occ = beds.get(w.beam_id)
        if not seg or not occ:
            continue
        checked += 1
        # 第一段 = 这趟"去取梁"的动身时刻（梁后头还会有 to_truck 之类的别的行程，不能用 max）
        assert w.t_acquire <= min(seg) + 1e-9, (
            f"{w.beam_id}：{w.resource} 到手({w.t_acquire:.3f}h)晚于龙门吊动身"
            f"({min(seg):.3f}h) —— 应该先占到位再开过去")
        # 占用不能早于"拿到名额"那一刻（拿到就报占用 = 排队时间被算成台座被占）
        assert occ[0].start >= w.t_acquire - 1e-9, (
            f"{w.beam_id}：{w.resource} 在 {occ[0].start:.3f}h 就算被占用，"
            f"而名额 {w.t_acquire:.3f}h 才到手 —— 排队不该算成占用")
    assert checked > 0, "样例里没有出现『等存梁位』的情形（用例失去意义，检查数据集）"


def test_to_truck_fetches_from_the_beams_own_pedestal(demo):
    """装车那步：龙门吊必须先**空驶到本梁自己那个存梁位**，再吊去装车位。

    旧行为：`to_truck` 没写取件点 → 引擎退回"从龙门吊当前位置出发"。实测 8 片里
    3 片从**别的存梁位**开过去（B32-001 停在 sto1、龙门吊从 sto3 出发），
    5 片**零长度移动**（一个段事件都不发，龙门吊原地不动、梁从台座上瞬移消失）。
    两个模式在回放里都是"梁凭空消失、龙门吊却到了装车位"。见 godot/TODO.md 第 11 条。
    """
    _cfg, out = demo
    store = ("sto1", "sto2", "sto3", "sto4")

    tt = {r.beam_id: r for r in out.steps if r.step == "to_truck"}
    assert tt, "样例里没有装车步（用例失去意义，检查数据集）"

    slots: dict[str, list] = {}
    for o in out.occupancy:
        if o.resource in store:
            slots.setdefault(o.beam_id, []).append(o)

    checked = 0
    for beam, r in tt.items():
        # 装车那一刻本梁**正占着**的那个存梁位。
        # 占位是"互斥早拿、占用晚报"，所以梁真在位期间恰好只该有一个。
        here = [o.resource for o in slots.get(beam, [])
                if o.start <= r.start + 1e-9 and (o.end is None or o.end >= r.start - 1e-9)]
        assert len(here) == 1, f"{beam}: 装车时占着 {here} 个存梁位，应当恰好 1 个"

        legs = [o for o in out.occupancy
                if o.beam_id == beam and str(o.step or "").startswith("to_truck")]
        dh = [o for o in legs if o.dh]
        load = [o for o in legs if not o.dh]
        assert dh, f"{beam}: 装车没有空驶取件腿 —— 龙门吊没去取梁（梁会瞬移）"
        assert load, f"{beam}: 装车没有载梁腿"

        first = min(load, key=lambda o: o.start)
        assert first.frm == here[0], (
            f"{beam}: 载梁腿从 {first.frm} 出发，但梁停在 {here[0]} "
            f"—— 龙门吊没去本梁那个存梁位")
        checked += 1
    assert checked > 0


def test_bind_move_marks_fetch_trip_as_deadhead(demo):
    """空车开过去接骨架那趟（bind 且无取件点）要标 `dh`，回放才不会给它上梁的颜色。"""
    cfg, out = demo
    binds = [s.name for r in cfg.routes.values() for s in r
             if s.move and s.move.get("bind") and "from" not in s.move
             and not s.move.get("from_bound")]
    if not binds:
        pytest.skip("该工序链里没有 bind 且无取件点的移动步")

    marked = {str(r.step) for r in out.steps if r.dh}
    missing = [b for b in binds if b not in marked]
    assert not missing, (
        f"这些 bind 移动没有标成空驶腿：{missing}（回放会把空车画成载着梁）"
        f"；实际标了 dh 的步名：{sorted(marked)}")
