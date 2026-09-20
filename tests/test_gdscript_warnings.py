"""GDScript 告警闸门：生产代码里一条解析告警都不许有。

**为什么需要它**：GDScript 告警**只在编辑器里出** —— headless 下三种最自然的查法
（运行时 `load()` 全项目脚本、`--check-only`、批量跑 `tests/test_*.gd`）**一条都不打印**。
于是测试套件对告警是全瞎的，它们只会静静攒着：2026-09-20 一次清点出 **43 处**，
攒了不知道多久没人发现。形状和 `godot/TODO.md` 第 8 条那个"没人跑的断言"一模一样 ——
**够不着的检查等于没检查**。

**怎么查得动**：告警档位（0=忽略 / 1=警告 / 2=错误）在**引擎启动时就读定了**，
运行时 `ProjectSettings.set_setting()` 改不动它 —— 必须落成文件。这里用
`godot/override.cfg`（Godot 会在 `project.godot` 之上叠加它），**不碰 `project.godot`**：
万一进程被打断，最坏只留一个可删的临时文件，而不是把用户的项目设置改坏。

**两边各自独立算**（本仓库规矩：断言要有牙）：

  · **该提哪些告警** —— 问引擎（`tests/warn_probe.gd` 打印的 `WARNSET` 行），
    **不写死名单**：Godot 将来加一类默认"警告"级的新告警，这里自动跟上。
  · **有没有告警** —— 也问引擎：提级后解析会硬失败，报出 `文件:行` + 原因。

**闸门自检**：拿到"零告警"之前先证明提级真的生效了（否则 override.cfg 一旦没被读进去，
这里会**假绿**）。这正是本仓库最恨的那类失败。

`res://tests` 由 `project.godot` 的 `directory_rules` 静音 —— 测试脚手架不与生产代码同标准，
所以这个闸门管的是**生产代码**。
"""
from __future__ import annotations

import glob
import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

GODOT = Path(__file__).resolve().parent.parent / "godot"
OVERRIDE = GODOT / "override.cfg"
PROBE = "res://tests/warn_probe.gd"
# 只认自己写的 override.cfg；没有这个标记的说明是用户的文件，不许动
MARKER = "; WARN-GUARD"

# `warn_probe.gd` 的 `WARNSET\t<名>\t<档位>`
_WARNSET_RE = re.compile(r"^WARNSET\t(?P<name>[^\t]+)\t(?P<level>\d+)$", re.M)
# 提级后的告警长这样（两行一组）：
#   SCRIPT ERROR: Parse Error: <原因> (Warning treated as error.)
#      at: GDScript::reload (res://<文件>:<行>)
_WARN_RE = re.compile(
    r"^SCRIPT ERROR: Parse Error: (?P<msg>.*?) \(Warning treated as error\.\)\s*\n"
    r"\s*at: GDScript::reload \(res://(?P<file>[^:)]+):(?P<line>\d+)\)",
    re.M,
)


# ---------------------------------------------------------------------------
# 找 Godot 可执行文件
# ---------------------------------------------------------------------------

def _find_godot() -> str | None:
    """`GODOT_BIN` 环境变量 → PATH → 几个常见位置。

    找不到就 **skip**（别人的机器上未必装了 Godot，红了也修不了）。
    """
    env = os.environ.get("GODOT_BIN")
    if env and Path(env).is_file():
        return env
    for name in ("godot", "godot4", "godot.exe"):
        hit = shutil.which(name)
        if hit:
            return hit
    home = Path.home()
    patterns = [
        str(home / "Desktop" / "Godot*"),
        str(home / "Downloads" / "Godot*"),
        "C:/Program Files/Godot*/*.exe",
        "C:/Program Files (x86)/Godot*/*.exe",
        "/usr/local/bin/godot*",
        "/usr/bin/godot*",
        "/Applications/Godot.app/Contents/MacOS/Godot",
    ]
    for pattern in patterns:
        for hit in sorted(glob.glob(pattern)):
            p = Path(hit)
            if not p.is_file() or p.suffix.lower() in (".zip", ".tar", ".gz", ".7z", ".txt", ".md"):
                continue
            if os.name == "nt" and p.suffix.lower() != ".exe":
                continue
            return str(p)
    return None


@pytest.fixture(scope="module")
def godot_bin() -> str:
    exe = _find_godot()
    if exe is None:
        pytest.skip(
            "找不到 Godot 可执行文件 —— 设 `GODOT_BIN` 指向它，或把它放进 PATH。"
            "（这条闸门查的是 GDScript 告警，没有 Godot 就查不了。）"
        )
    return exe


# ---------------------------------------------------------------------------
# 跑探针
# ---------------------------------------------------------------------------

def _run_probe(godot: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [godot, "--headless", "--path", str(GODOT), "--script", PROBE],
        capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=300,
    )


def _levels(stdout: str) -> dict[str, int]:
    return {m["name"]: int(m["level"]) for m in _WARNSET_RE.finditer(stdout)}


def _warnings(proc: subprocess.CompletedProcess[str]) -> list[tuple[str, int, str]]:
    """解析 stderr 里的告警（去重）。只认 `(Warning treated as error.)` 那两行一组 ——

    autoload 在 `--script` 模式下没注册，会额外报 `Identifier not found: AppState`
    之类的**编译错误**，那不是告警，这里天然不会收进来。
    """
    seen, out = set(), []
    for m in _WARN_RE.finditer(proc.stderr):
        key = (m["file"], int(m["line"]), m["msg"])
        if key not in seen:
            seen.add(key)
            out.append(key)
    return sorted(out)


def _clear_stale_override() -> None:
    """上次跑被打断留下的 override.cfg：有我们的标记就删，没有就是用户的文件。"""
    if not OVERRIDE.exists():
        return
    if MARKER in OVERRIDE.read_text(encoding="utf-8", errors="replace"):
        OVERRIDE.unlink()
    else:
        pytest.fail(
            f"{OVERRIDE} 已存在，但不是本闸门生成的（没有 `{MARKER}` 标记）。"
            "先确认它是什么再跑 —— 这个文件会覆盖项目设置。"
        )


# ---------------------------------------------------------------------------
# 闸门
# ---------------------------------------------------------------------------

def test_no_gdscript_warnings(godot_bin: str) -> None:
    _clear_stale_override()

    # ① 问引擎：现在哪些告警是"警告"级
    baseline = _levels(_run_probe(godot_bin).stdout)
    to_escalate = sorted(n for n, lv in baseline.items() if lv == 1)
    if not to_escalate:
        pytest.fail(
            "没找到任何处于『警告』级的 GDScript 告警 —— 这条闸门就形同虚设了。"
            "检查 `godot/project.godot` 的 `[debug]` 节是不是被整段设成了 0。"
        )

    # ② 用 override.cfg 把它们提成"错误"级（临时文件，`finally` 里删）
    OVERRIDE.write_text(
        f"{MARKER} 由 tests/test_gdscript_warnings.py 生成，跑完自动删除。\n"
        f"[debug]\n\n"
        + "\n".join(f"gdscript/warnings/{n}=2" for n in to_escalate)
        + "\n",
        encoding="utf-8",
    )
    try:
        proc = _run_probe(godot_bin)

        # ③ 自检：先证明提级**真的被读进去了**，否则下面的"零告警"是假绿
        after = _levels(proc.stdout)
        not_applied = [n for n in to_escalate if after.get(n) != 2]
        if not_applied:
            pytest.fail(
                "闸门自检失败：override.cfg 里的提级没生效（" + ", ".join(not_applied)
                + "）。此时『零告警』不可信 —— 先修好闸门本身，别急着信结果。"
            )

        # ④ 真正的断言
        found = _warnings(proc)
    finally:
        OVERRIDE.unlink(missing_ok=True)

    if found:
        detail = "\n".join(f"    {f}:{ln}  {msg}" for f, ln, msg in found)
        pytest.fail(
            f"生产代码里有 {len(found)} 处 GDScript 告警：\n{detail}\n\n"
            "`res://tests` 下的不在此列（`directory_rules` 已静音）。改法三选一：\n"
            "  · 参数/局部变量没人用 → 名字前加 `_`，或直接删掉；\n"
            "  · 遮蔽了 `Node.name` / `Node2D.scale` 这类基类属性 → 改名（别加 `_`：\n"
            "    那不是『没人用』，是『撞名』，改完顺手确认没读错 `self.xxx`）；\n"
            "  · 整数除法/静态方法经实例调 → 写显式浮点除、或按 Godot 的提示调。\n"
            "详情见 `godot/DEVELOPMENT.md` 的告警一节。"
        )
