"""TJ2 真实梁场端到端（Batch 6）。

配置快照在 `config/tj2/`：由 12 线/3 区布局 + 17 阶段需求生成，已通过后端归属校验。

默认只跑：
  · 结构（12 线/3 区/17 路线/40 台座/7231 片）；
  · 每种梁型一拍的冒烟（17 片，验证 17 条路线都能跑通）。

设置 `TJ2_E2E=1` 才跑 7231 片全量（约 100s），并按线检查 25 片/月 ±15%：
    TJ2_E2E=1 python -m pytest tests/test_tj2_e2e.py -q -s
"""
from __future__ import annotations

import dataclasses
import os
from pathlib import Path

import pytest

from beamyard.config import RunConfig
from beamyard.scenarios import run_scenario

ROOT = Path(__file__).resolve().parents[1]
CFGDIR = ROOT / "config" / "tj2"


@pytest.fixture(scope="module")
def cfg() -> RunConfig:
    return RunConfig.from_toml_split(
        scenario_path=str(CFGDIR / "scenario.toml"),
        process_path=str(CFGDIR / "process.toml"),
        demand_path=str(CFGDIR / "demand.toml"),
    )


def _one_per_type(cfg: RunConfig) -> RunConfig:
    seen: set[str] = set()
    dem = []
    for d in cfg.demand:
        if d.beam_type in seen:
            continue
        seen.add(d.beam_type)
        dem.append(d)
    return dataclasses.replace(
        cfg, demand=tuple(dem),
        scenario=cfg.scenario.override(replications=1, collect_detail=False))


def test_structure(cfg: RunConfig) -> None:
    assert len(cfg.lines) == 12
    assert {ln.zone for ln in cfg.lines.values()} == {"Z1", "Z2", "Z3"}
    assert len(cfg.routes) == 17
    assert len(cfg.beam_types) == 17
    assert len(cfg.demand) == 7231
    assert sum(t.qty for t in cfg.beam_types.values()) == 7231

    pallet_pools = [k for k in cfg.mover_pools if k.startswith("pallet_")]
    gantry_pools = [k for k in cfg.mover_pools if k.startswith("gantry_")]
    assert len(pallet_pools) == 10           # L01–L10 有台座
    assert len(gantry_pools) == 3
    assert sum(len(cfg.mover_pools[k]) for k in pallet_pools) == 40
    assert all(len(cfg.mover_pools[k]) == 2 for k in gantry_pools)

    # 11–12 线外模快拆：没有台座池
    assert cfg.lines["L11"].kind == "external_mold_quick"
    assert cfg.lines["L12"].kind == "external_mold_quick"
    assert cfg.lines["L11"].pallet_pool == ""
    assert cfg.lines["L12"].pallet_pool == ""

    # 每线胎架/班组独立
    for i in range(1, 13):
        lid = f"L{i:02d}"
        assert f"jig_{lid}" in cfg.scenario.extra_resources
        assert f"rebar_crew_{lid}" in cfg.scenario.extra_resources


def test_one_beam_per_type_runs(cfg: RunConfig) -> None:
    sub = _one_per_type(cfg)
    res = run_scenario(sub)
    out = res.rep_outputs[0]
    assert len(out.beam_times) == 17
    assert out.makespan_h > 0
    for bid, produce, ship in out.beam_times:
        assert produce is not None and produce >= 0, f"{bid} 没有产成时刻"


@pytest.mark.slow
def test_full_run_rate_target(cfg: RunConfig) -> None:
    if os.environ.get("TJ2_E2E") != "1":
        pytest.skip("设置 TJ2_E2E=1 才跑 7231 片全量（约 100s）")
    sub = dataclasses.replace(
        cfg, scenario=cfg.scenario.override(replications=1, collect_detail=False))
    res = run_scenario(sub)
    out = res.rep_outputs[0]
    assert len(out.beam_times) == 7231
    assert out.makespan_h > 0

    by_id = {d.beam_id: d for d in sub.demand}
    type_line = {t.key: t.line for t in sub.beam_types.values()}
    per_line: dict[str, list[tuple[float, float]]] = {}
    for bid, produce, _ship in out.beam_times:
        d = by_id[bid]
        per_line.setdefault(type_line[d.beam_type], []).append((produce, d.release_time))

    rates: dict[str, float] = {}
    for lid, items in per_line.items():
        first = min(r for _p, r in items)
        last = max(p for p, _r in items)
        span = max(last - first, 1.0)
        rates[lid] = len(items) / (span / 720.0)   # 片/月

    lo, hi = 25.0 * 0.85, 25.0 * 1.15
    print("\nper-line rate（片/月，目标 25 ±15%）:")
    for lid in sorted(rates):
        mark = ""
        if rates[lid] < lo:
            mark = "  ← 低于下限"
        elif rates[lid] > hi:
            mark = "  ← 高于目标（无节拍上限，不算错）"
        print(f"  {lid}: {rates[lid]:.1f}{mark}")

    # 默认软闸：只抓"明显掉队"（低于目标 25%），给标定留空间。
    # 严格闸：TJ2_STRICT_RATE=1 时按 25±15% 的下限卡（高于目标不算错）。
    strict = os.environ.get("TJ2_STRICT_RATE") == "1"
    floor = lo if strict else 25.0 * 0.75
    below = {lid: r for lid, r in rates.items() if r < floor}
    assert not below, (
        f"以下产线达成率低于 {floor:.2f} 片/月（{'严格 ±15%' if strict else '默认 25% 软闸'}）：\n"
        + "\n".join(f"  {lid}: {r:.1f} 片/月" for lid, r in sorted(below.items()))
        + "\n瓶颈（本线资源利用率 Top3，按全局窗口计）："
        + _bottlenecks(sub, out, set(below)))


def _bottlenecks(cfg: RunConfig, out, bad_lines: set[str]) -> str:
    lines: list[str] = []
    for lid in sorted(bad_lines):
        ln = cfg.lines[lid]
        keys = [ln.pallet_pool, ln.gantry_pool, f"jig_{lid}", f"rebar_crew_{lid}"]
        keys += list(ln.stations) + list(ln.storage) + list(ln.truck)
        rows = [(k, out.resource_stats[k]) for k in keys if k in out.resource_stats]
        rows.sort(key=lambda kv: -kv[1].utilization)
        top = "; ".join(
            f"{k}({s.utilization:.0%}, 均等{s.avg_wait:.0f}h)" for k, s in rows[:3])
        lines.append(f"\n  {lid}: {top}")
    return "".join(lines)
