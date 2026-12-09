"""跨端字段闸门：前端能表达的字段集合 == 后端能接受的字段集合。

**为什么需要它**（`godot/PLAN_m3_base.md` §5.4）：两个方向的待遇不一样 ——

    trace（输出侧）  meta.version，老回放读新数据 push_error 要求重导
    TOML（输入侧）   **没有版本号、没有闸门**

trace 之所以 v2→v5 每次升版都安全，是因为有闸门兜着；配置侧没有，
所以 13.11/13.12 给后端加了 `StepDef.at` / `move.to_bound` 之后，
前端（`route_step.gd` / `toml_writer.gd`）**落后了两版，一声不吭** ——
AI 照着 `config_schema.md` 写对的东西，会被前端丢掉或判成"未知键"。

**两边各自独立算**（本仓库规矩：断言要有牙，不许同源循环论证）：

  · 后端侧 —— 真 `dataclasses.fields()` 取字段、真拿 `StepDef` **做探针**试键，
    不看源码文本；
  · 前端侧 —— 从 `.gd` 源码文本里抽键名，**不 import 任何 Python 侧定义**。

任一边多/少一个键都判红：后端多了 = 前端又落后了；前端多了 = 前端自创了后端不认的字段。
"""
from __future__ import annotations

import dataclasses
import re
from pathlib import Path

from beamyard.config import BeamTypeDef, LineDef, MoverDef, ScenarioParams, StepDef, TrackDef

GODOT = Path(__file__).resolve().parent.parent / "godot"


# ---------------------------------------------------------------------------
# 前端侧：从 GDScript 源码抽键集合（独立计算，不依赖 Python 侧任何定义）
# ---------------------------------------------------------------------------

def _gd_text(relpath: str) -> str:
    return (GODOT / relpath).read_text(encoding="utf-8")


def _gd_vars(relpath: str) -> set[str]:
    """数据类声明的键 = 源文件顶层的 `var xxx`。

    只取 `^var`（行首、无缩进）—— 函数体里的局部变量有缩进，不会误收。
    """
    return set(re.findall(r"^var\s+(\w+)", _gd_text(relpath), re.M))


def frontend_step_keys() -> set[str]:
    keys = _gd_vars("scripts/data/route_step.gd")
    # Godot 里 `load` 会遮蔽内建 load()，字段名用 load_key；TOML 键仍是 load。
    # 这条映射是**故意的**，不是漂移。
    if "load_key" in keys:
        keys.discard("load_key")
        keys.add("load")
    return keys


def frontend_track_keys() -> set[str]:
    return _gd_vars("scripts/data/track_def.gd")


def frontend_mover_keys() -> set[str]:
    return _gd_vars("scripts/data/mover_def.gd")


def frontend_scenario_keys() -> set[str]:
    return _gd_vars("scripts/data/scenario_params.gd")


def frontend_line_keys() -> set[str]:
    return _gd_vars("scripts/data/line_def.gd")


def frontend_beam_type_keys() -> set[str]:
    return _gd_vars("scripts/data/beam_type_def.gd")


def frontend_move_keys() -> set[str]:
    """前端认的 move 键 = `validate_route` 里那个白名单（"含未知键就报错"的那条）。"""
    m = re.search(r"if key not in \[([^\]]*)\]", _gd_text("scripts/io/toml_writer.gd"))
    assert m, "toml_writer.gd 里找不到 move 键白名单（`if key not in [...]`）—— 改名了？"
    return set(re.findall(r'"(\w+)"', m.group(1)))


# ---------------------------------------------------------------------------
# 后端侧：真对象 / 真行为
# ---------------------------------------------------------------------------

def backend_fields(cls) -> set[str]:
    return {f.name for f in dataclasses.fields(cls)}


def _step_accepts_move(move: dict) -> bool:
    try:
        StepDef("probe", 0.0, move=move)
        return True
    except ValueError:
        return False


def backend_move_keys() -> set[str]:
    """后端接受的 move 键 —— **探针试**出来的，不读 `config.py` 源码文本。

    每个候选键都用**自己合法的值形态**试（如 `occupy` 只用于 `to` 为数组），
    这样"报错"只可能因为键本身不被认。`mover` 与目标位是构造用的骨架，直接计入。
    """
    # 骨架：每个探针都必须先有一条合法基线，否则分不清是键的问题还是值的问题
    probes = {
        "from": ({"mover": "g1", "to": "a", "from": "b"}, "位置名"),
        "from_bound": ({"mover": "g1", "to": "a", "from_bound": True}, "bool"),
        "bind": ({"mover": "g1", "to": "a", "bind": True}, "bool"),
        "occupy": ({"mover": "g1", "to": ["a"], "occupy": True}, "bool（to 须为数组）"),
        "empty_by_gantry": ({"mover": "g1", "to": "a", "empty_by_gantry": True},
                            "bool（空台座 0h 龙门吊搬运）"),
    }
    accepted = {"mover", "to", "to_bound"}
    for key, (move, _shape) in probes.items():
        if _step_accepts_move(move):
            accepted.add(key)
    return accepted


# ---------------------------------------------------------------------------
# 闸门本体的牙：探针必须真的会拒
# ---------------------------------------------------------------------------

def test_probe_rejects_a_key_that_cannot_exist() -> None:
    """牙：拿一个必然不存在的键试，探针必须拒 —— 否则上面的"接受"全是假的。"""
    assert not _step_accepts_move({"mover": "g1", "to": "a", "definitely_not_a_key": True})


def test_probe_baselines_are_valid() -> None:
    """牙：探针用的基线必须是合法配置，否则"被拒"是基线的问题、不是键的问题。"""
    assert _step_accepts_move({"mover": "g1", "to": "a"})
    assert _step_accepts_move({"mover": "g1", "to_bound": True})


# ---------------------------------------------------------------------------
# 五张面：步 / move / 轨道 / 移动体 / 场景
# ---------------------------------------------------------------------------

def _diff(frontend: set[str], backend: set[str]) -> str:
    missing = sorted(backend - frontend)   # 后端有、前端表达不出来
    extra = sorted(frontend - backend)     # 前端自创的
    lines = []
    if missing:
        lines.append(f"  前端缺（后端已接受，前端写不出/认不出）：{missing}")
    if extra:
        lines.append(f"  前端多（后端不认，写出去会被拒）：{extra}")
    return "\n".join(lines)


def test_step_keys_match() -> None:
    """工序步键：`StepDef` ↔ `RouteStep`（+ `toml_writer` 的写出）。"""
    fe, be = frontend_step_keys(), backend_fields(StepDef)
    assert fe == be, f"工序步字段不一致：\n{_diff(fe, be)}"


def test_move_keys_match() -> None:
    """move 字典键：`StepDef.__post_init__` 的白名单 ↔ `toml_writer.validate_route`。"""
    fe, be = frontend_move_keys(), backend_move_keys()
    assert fe == be, f"move 键不一致：\n{_diff(fe, be)}"


def test_track_keys_match() -> None:
    """轨道键：`TrackDef` ↔ `godot/scripts/data/track_def.gd`。"""
    fe, be = frontend_track_keys(), backend_fields(TrackDef)
    assert fe == be, f"轨道字段不一致：\n{_diff(fe, be)}"


def test_mover_keys_match() -> None:
    """移动体键：`MoverDef` ↔ `godot/scripts/data/mover_def.gd`。"""
    fe, be = frontend_mover_keys(), backend_fields(MoverDef)
    assert fe == be, f"移动体字段不一致：\n{_diff(fe, be)}"


def test_scenario_keys_match() -> None:
    """场景键：`ScenarioParams` ↔ `godot/scripts/data/scenario_params.gd`。"""
    fe, be = frontend_scenario_keys(), backend_fields(ScenarioParams)
    assert fe == be, f"场景字段不一致：\n{_diff(fe, be)}"


def test_line_keys_match() -> None:
    """产线键：`LineDef` ↔ `godot/scripts/data/line_def.gd`。"""
    fe, be = frontend_line_keys(), backend_fields(LineDef)
    assert fe == be, f"产线字段不一致：\n{_diff(fe, be)}"


def test_beam_type_keys_match() -> None:
    """梁型/阶段键：`BeamTypeDef` ↔ `godot/scripts/data/beam_type_def.gd`。"""
    fe, be = frontend_beam_type_keys(), backend_fields(BeamTypeDef)
    assert fe == be, f"梁型字段不一致：\n{_diff(fe, be)}"