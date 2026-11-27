"""梁型/模板位规格（MVP）：长度/截面精确相等，边/中按能力集合匹配。

两条地基：
1. 写入 `demand.toml` / `process.toml` 的规格字段必须能原样读回（前后端字段一致）；
2. 后端归属校验必须**硬拒**规格越界 —— 40m 型配 30m 模板、边梁型配中梁模板
   都不能跑通，否则报表照出、数字全错。
"""
from __future__ import annotations

import dataclasses
from pathlib import Path

import pytest

from beamyard.config import (
    BeamTypeDef,
    LineDef,
    RunConfig,
    ScenarioParams,
    StepDef,
)
from beamyard.data import BeamItem
from beamyard.import_xlsx import _SPEC_BY_LABEL, _TYPE_MOLD_BY_TEMPLATE
from beamyard.ownership import OwnershipError, validate_ownership


def _cfg() -> RunConfig:
    lines = {
        "L01": LineDef(line_id="L01", zone="Z1", length_m=40.0, section="box",
                       molds=("", "mid"),
                       form_specs={"f01": {"length_m": 40.0, "section": "box",
                                           "mold": "mid"}}),
    }
    types = {
        "T": BeamTypeDef(key="T", line="L01", zone="Z1", length_m=40.0,
                         section="box", mold="mid", qty=1),
    }
    cfg = RunConfig(
        scenario=ScenarioParams(replications=1, debug=True, collect_detail=False),
        routes={"T": (StepDef("go", 1.0),)},
        demand=(BeamItem("T-001", "T"),),
        lines=lines,
        beam_types=types,
    )
    return cfg


def _type(cfg: RunConfig, **over) -> BeamTypeDef:
    d = {"key": "T", "line": "L01", "zone": "Z1", "length_m": 40.0,
         "section": "box", "mold": "mid", "qty": 1}
    d.update(over)
    cfg.beam_types["T"] = BeamTypeDef(**d)
    return cfg.beam_types["T"]


def test_matching_spec_passes() -> None:
    validate_ownership(_cfg())


def test_length_mismatch_rejected() -> None:
    cfg = _cfg()
    _type(cfg, length_m=30.0)
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "T" in str(e.value) and "不一致" in str(e.value)


def test_section_mismatch_rejected() -> None:
    cfg = _cfg()
    _type(cfg, section="t")
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "不一致" in str(e.value)


def test_mold_not_in_line_caps_rejected() -> None:
    cfg = _cfg()
    _type(cfg, mold="edge")
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "edge" in str(e.value) and "可接受" in str(e.value)


def test_type_without_spec_on_spec_line_rejected() -> None:
    cfg = _cfg()
    _type(cfg, length_m=0.0, section="")
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "没写全" in str(e.value)


def test_type_spec_on_legacy_line_rejected() -> None:
    cfg = _cfg()
    cfg.lines["L01"] = LineDef(line_id="L01", zone="Z1")
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "没声明规格" in str(e.value)


def test_legacy_both_empty_passes() -> None:
    cfg = _cfg()
    cfg.lines["L01"] = LineDef(line_id="L01", zone="Z1")
    cfg.beam_types["T"] = BeamTypeDef(key="T", line="L01", zone="Z1", qty=1)
    validate_ownership(cfg)


def _cfg_with_form(spec: dict, **type_over) -> RunConfig:
    """线级规格放行、但某个模板工位规格不匹配 —— 手改/AI 链的形状。"""
    cfg = _cfg()
    d = {"key": "T", "line": "L01", "zone": "Z1", "length_m": 40.0,
         "section": "box", "mold": "mid", "qty": 1}
    d.update(type_over)
    return dataclasses.replace(
        cfg,
        scenario=ScenarioParams(
            replications=1, debug=True, collect_detail=False,
            extra_resources={"f01": 1}),
        lines={"L01": LineDef(
            line_id="L01", zone="Z1", length_m=40.0, section="box",
            molds=("edge", "mid"), stations=("f01",),
            form_specs={"f01": spec})},
        routes={"T": (StepDef("occupy_form", 1.0, acquire=("f01",)),)},
        beam_types={"T": BeamTypeDef(**d)},
    )


def test_form_spec_matching_passes() -> None:
    cfg = _cfg_with_form({"length_m": 40.0, "section": "box", "mold": "mid"})
    validate_ownership(cfg)


def test_form_spec_length_has_teeth() -> None:
    cfg = _cfg_with_form({"length_m": 30.0, "section": "box", "mold": "mid"})
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "f01" in str(e.value) and "30m" in str(e.value)


def test_form_spec_edge_cannot_use_mid_form() -> None:
    """线级 molds 同时有 edge/mid，但这一座模板位只产中梁 —— 边梁型不能占。"""
    cfg = _cfg_with_form({"length_m": 40.0, "section": "box", "mold": "mid"},
                         mold="edge")
    with pytest.raises(OwnershipError) as e:
        validate_ownership(cfg)
    assert "f01" in str(e.value) and "edge" in str(e.value)


def test_spec_roundtrip_through_toml(tmp_path: Path) -> None:
    cfg = _cfg()
    cfg.to_toml_split(tmp_path)
    back = RunConfig.from_toml_split(
        tmp_path / "scenario.toml", tmp_path / "process.toml", tmp_path / "demand.toml")
    ln = back.lines["L01"]
    assert ln.length_m == pytest.approx(40.0)
    assert ln.section == "box"
    assert tuple(ln.molds) == ("", "mid")
    assert ln.form_specs["f01"]["length_m"] == pytest.approx(40.0)
    assert ln.form_specs["f01"]["mold"] == "mid"
    t = back.beam_types["T"]
    assert t.length_m == pytest.approx(40.0)
    assert t.section == "box"
    assert t.mold == "mid"


def test_import_label_mapping_is_explicit() -> None:
    assert _SPEC_BY_LABEL["40米箱梁"] == (40.0, "box")
    assert _SPEC_BY_LABEL["30米T梁"] == (30.0, "t")
    assert _SPEC_BY_LABEL["20米双T"] == (20.0, "double_t")
    # “中边共用”不锁边/中；布局把模板位设成 both 即可同时接两种型
    assert _TYPE_MOLD_BY_TEMPLATE["中边共用1套"] == ""
    assert _TYPE_MOLD_BY_TEMPLATE["中梁1套"] == "mid"
