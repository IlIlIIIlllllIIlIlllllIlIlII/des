"""`report.json` 必须是**严格 JSON** —— 因为消费它的是 Godot。

## 为什么单开一条

`json.dump` 的 `allow_nan` 默认是 `True`：它会照样把裸 `NaN` 写出去。
Python 的 `json.load` 认得那个字面量，所以**在后端这边看不出任何问题** ——
但 `jq`、JS、**Godot 的 `JSON`** 都不认，整个文件直接解析失败。

而**缺省路径就产 NaN**：`completion_stats()` 在 `n < 2` 时把 `ci_lo/ci_hi` 设成
`float("nan")`（那是有意的 —— "样本太少，没有有效区间"），
而前端的试运行**写死 `-r 1`**（`parse_gate.gd::trial_argv`）。所以只要导出一次就撞上。

这条测试**直接构造那个结果**（不真跑仿真，那样才快得住、也才咬得准）——
它验的是"序列化这一层会不会写出非法 JSON"，不是"仿真跑得对不对"。
"""
from __future__ import annotations

import json
import math
import re

from beamyard.config import ScenarioParams
from beamyard.scenarios import ScenarioResult, completion_stats, save_results


def _n1_result() -> ScenarioResult:
    """一次复现的结果 —— `ci95` 必然是 nan（这正是缺省路径）。"""
    stats = completion_stats([100.0])
    assert math.isnan(stats.ci_lo) and math.isnan(stats.ci_hi), "夹具前提：n=1 的 CI 是 nan"
    # `rep_outputs` 留空：`save_results` 里那段利用率有 `if r.rep_outputs and ...` 兜着，
    # 而这里要验的是序列化，不是利用率。
    return ScenarioResult(scenario=ScenarioParams(), rep_outputs=(), stats=stats)


def test_ci_is_nan_at_n1_the_premise():
    """先把前提钉住 —— 不然下面两条会变成"验一个不会发生的事"。"""
    s = completion_stats([1.0])
    assert math.isnan(s.ci_lo) and math.isnan(s.ci_hi)
    assert not math.isnan(s.mean) and not math.isnan(s.p90)


def test_report_json_has_no_bare_nan(tmp_path):
    path = tmp_path / "report.json"
    save_results([_n1_result()], str(path))

    text = path.read_text(encoding="utf-8")
    # 逐行看，**别用 `in`** —— `NaN` 也可能是某个键名/注释的一部分（这里没有，
    # 但"grep 子串当断言"是这仓库踩过的坑：注释里提到不算数）。
    for i, line in enumerate(text.split("\n"), 1):
        assert not re.search(r"\bNaN\b|\bInfinity\b", line), f"第 {i} 行有裸 NaN/Infinity：{line!r}"

    # **能被严格解析**才是真格的：Python 自己认 NaN，所以还得看"换个人来读"。
    # `parse_constant` 只在遇到 NaN/Infinity 时被调用 —— 它被调到就说明文件不干净。
    def _boom(name: str):
        raise AssertionError(f"文件里有裸 {name} —— 严格 JSON 的读方会整个解析失败")

    data = json.loads(text, parse_constant=_boom)
    ci = data["results"][0]["completion"]["ci95"]
    assert ci == [None, None], f"n<2 时 CI 该写成 null（'没有有效区间'），实得 {ci}"
    # 而且**别的数字一个都没被顺手改成 null**
    comp = data["results"][0]["completion"]
    assert comp["mean_h"] == 100.0 and comp["p90_h"] == 100.0 and comp["n"] == 1


def test_finite_numbers_survive_the_sanitizer(tmp_path):
    """反向对照：`_json_safe` **只动非有限数**，正常数值一个都不许碰。

    少了这条，"把整个结果换成 null"那种明显错误的实现也能过上面那条。
    """
    from beamyard.scenarios import _json_safe

    obj = {"a": 0.0, "b": -1.5, "c": [1, 2, 3], "d": {"e": 1e300}}
    assert _json_safe(obj) == obj

    assert _json_safe({"x": float("nan")}) == {"x": None}
    assert _json_safe([float("inf"), float("-inf")]) == [None, None]
    # 嵌套里也要走到（`mean_utilization` 就是一层 dict）
    assert _json_safe({"m": {"k": float("nan")}}) == {"m": {"k": None}}
    # **非 float 的东西不动**：字符串里的 "NaN" 是内容，不是数值
    assert _json_safe({"s": "NaN"}) == {"s": "NaN"}
