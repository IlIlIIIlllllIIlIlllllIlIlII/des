"""模板种类（`mold`）资源的两条地基：

1. `form_<mold>` **必须和内置 `form` 同锁序段**。路线是「先装模 → 再浇筑」；
   若自定义资源被排到最后，`form_edge` 的锁序会高于 `concrete_placer`，
   引擎按真死锁风险拒绝（`_check_route_acyclic`）。
2. `[[beam_types]].mold` 必须能被后端解析 —— 前端 `BeamTypeDef` 有这个字段，
   前后端字段要一一对应（`tests/test_frontend_field_parity.py` 有牙）。
"""
from __future__ import annotations

from beamyard.config import ScenarioParams, _parse_beam_types


def test_form_mold_resources_keep_form_lock_order() -> None:
    s = ScenarioParams(
        form_sets=1,
        extra_resources={"form_edge": 1, "form_mid": 2, "steam_shed": 1},
    )
    caps = s.build_resource_capacities()
    order = list(caps)

    assert order.index("bed") < order.index("form") < order.index("concrete_placer")
    # 模板种类资源紧跟 form，且早于 concrete_placer —— 否则装模后浇筑会逆锁序
    assert order.index("form") < order.index("form_edge") < order.index("concrete_placer")
    assert order.index("form") < order.index("form_mid") < order.index("concrete_placer")
    # 其它自定义资源仍然在最后
    assert order.index("concrete_placer") < order.index("steam_shed")
    assert caps["form_edge"] == 1
    assert caps["form_mid"] == 2


def test_extra_resource_can_still_override_builtin() -> None:
    s = ScenarioParams(form_sets=1, extra_resources={"form": 5, "steam_shed": 1})
    caps = s.build_resource_capacities()
    assert caps["form"] == 5
    assert list(caps).index("form") < list(caps).index("concrete_placer")


def test_beam_type_mold_is_parsed() -> None:
    parsed = _parse_beam_types({"beam_types": [
        {"key": "E40_L01", "line": "L01", "mold": "edge"},
        {"key": "M40_L01", "line": "L01", "mold": " mid "},
    ]})
    assert parsed["E40_L01"].mold == "edge"
    # 两端空白应当被吃掉，否则会拼出 `form_ mid ` 这种资源键
    assert parsed["M40_L01"].mold == "mid"
