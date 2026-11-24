"""按线/区/型的 KPI（Batch 8）。

梁号故意写成 `T_L01-001` 这种**带前缀**的形式，但测试仍然要求 KPI 从
`cfg.beam_types` 取归属 —— 老 `analyze.py` 的 `bid.split('-')[0]` 在自定义
梁号下会算错；这里的牙保证新路径不靠梁号。
"""
from __future__ import annotations

import json

from beamyard.kpi import all_kpis
from beamyard.scenarios import run_scenario, save_results


def test_kpi_by_line_zone_type(small_multiline_run) -> None:
    cfg, out = small_multiline_run
    k = all_kpis(cfg, out)
    assert set(k["by_line"]) == {"L01", "L02"}
    l1 = k["by_line"]["L01"]
    assert l1["planned_qty"] == 2
    assert l1["produced_qty"] == 2
    assert l1["zone"] == "Z1"
    assert l1["display_name"] == "1号产线"
    assert l1["rate_per_month"] is not None and l1["rate_per_month"] > 0

    z = k["by_zone"]["Z1"]
    assert z["planned_qty"] == 4
    assert z["produced_qty"] == 4
    assert set(z["lines"]) == {"L01", "L02"}
    assert z["gantry_pool"] == "gantry_Z1"

    t = k["by_type"]["T_L01"]
    assert t["label"] == "甲型"
    assert t["line"] == "L01" and t["zone"] == "Z1"
    assert t["planned_qty"] == 2 and t["produced_qty"] == 2
    assert t["late_qty"] == 0
    assert t["avg_cycle_h"] is not None and t["avg_cycle_h"] > 0


def test_save_results_embeds_kpis(tmp_path, small_multiline_run) -> None:
    cfg, _out = small_multiline_run
    res = run_scenario(cfg)
    path = tmp_path / "report.json"
    save_results([res], str(path))
    d = json.loads(path.read_text(encoding="utf-8"))
    kpis = d["results"][0]["kpis"]
    assert kpis["by_line"]["L01"]["produced_qty"] == 2
    assert kpis["by_zone"]["Z1"]["produced_qty"] == 4
    assert kpis["by_type"]["T_L02"]["label"] == "乙型"
