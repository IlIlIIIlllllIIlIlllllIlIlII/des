"""过程事件日志导出：事件流结构、排序、与原始记录一致。"""
import json
import os

from beamyard.config import RunConfig
from beamyard.model import SimulationEngine
from beamyard.trace import build_trace, export_trace

from .conftest import const_run
from .test_mover import _ring_cfg


def _demo_cfg():
    return RunConfig.from_toml("config/demo_ring/base.toml")


def test_events_sorted_non_decreasing():
    cfg = _demo_cfg()
    out = SimulationEngine(cfg).run_replication(0)
    ts = [e["t"] for e in build_trace(cfg, out)["events"]]
    assert ts == sorted(ts)


def test_occ_events_pair_with_records():
    cfg = _demo_cfg()
    out = SimulationEngine(cfg).run_replication(0)
    tr = build_trace(cfg, out)["events"]
    # 注意：并行子路线可能同刻同(资源,梁)产生多条占用（list 保留多重），不用 set 计数
    acq = [(e["resource"], e["beam"], e["t"]) for e in tr if e["type"] == "occ_acquire"]
    rel = [(e["resource"], e["beam"], e["t"]) for e in tr if e["type"] == "occ_release"]
    assert len(acq) == len([o for o in out.occupancy])
    assert len(rel) == len(acq)
    assert {o.resource for o in out.occupancy} == {r for r, _b, _t in acq}


def test_step_events_pair_with_records():
    cfg = _demo_cfg()
    out = SimulationEngine(cfg).run_replication(0)
    tr = build_trace(cfg, out)["events"]
    # 键里带 dh：腿名已是**裸步名**（trace v3 起 `@空驶` 退场），
    # 同一个步名会同时有空驶腿与载运腿 —— 只按 (beam, step, t) 去重会漏计
    starts = {(e["beam"], e["step"], e["t"], bool(e.get("dh")))
              for e in tr if e["type"] == "beam_step_start"}
    ends = {(e["beam"], e["step"], e["t"], bool(e.get("dh")))
            for e in tr if e["type"] == "beam_step_end"}
    assert len(starts) == len([r for r in out.steps])
    assert len(ends) == len(starts)
    # 空驶腿也导出，且靠 dh 字段认（不再是名字后缀）
    assert any(e.get("dh") for e in tr if e["type"] == "beam_step_start")


def test_meta_contains_scene_info():
    cfg = _demo_cfg()
    out = SimulationEngine(cfg).run_replication(0)
    meta = build_trace(cfg, out)["meta"]
    assert "tracks" in meta and "ring" in meta["tracks"]
    assert "movers" in meta and "gantry1" in meta["movers"]
    assert len(meta["beams"]) == 3
    assert "storage" in meta["resources"]
    assert meta["resources"]["gantry1"]["cap"] == 1


def test_export_trace_json_loads(tmp_path):
    cfg = _demo_cfg()
    out = SimulationEngine(cfg).run_replication(0)
    p = str(tmp_path / "trace.json")
    export_trace(cfg, out, p)
    data = json.load(open(p, encoding="utf-8"))
    assert data["events"]
    # 含轨道段占用事件（供龙门吊轨迹渲染）
    assert any(e["type"] == "occ_acquire" and e["resource"].startswith("ring:")
               for e in data["events"])


def test_trace_beam_timeline_key_points():
    """抽查时间轴：B32-001 占用 storage 在~134.5h、beam_shipped 在~960h。"""
    cfg = _demo_cfg()
    out = SimulationEngine(cfg).run_replication(0)
    tr = build_trace(cfg, out)["events"]
    st_acq = next(e for e in tr if e["type"] == "occ_acquire"
                  and e["resource"] == "storage" and e["beam"] == "B32-001")
    assert abs(st_acq["t"] - 134.5) < 1.0
    shipped = next(e for e in tr if e["type"] == "beam_shipped" and e["beam"] == "B32-001")
    assert abs(shipped["t"] - 960.0) < 1.0

def test_export_trace_is_atomic(tmp_path, monkeypatch):
    """回放端可能在后端写到一半时读 —— 失败/写到一半不能留下截断的 trace.json。"""
    cfg = _demo_cfg()
    out = SimulationEngine(cfg).run_replication(0)
    target = tmp_path / "trace.json"
    target.write_text('{"old": true}', encoding="utf-8")
    tmp = tmp_path / "trace.json.tmp"

    def boom(*_a, **_k):
        raise RuntimeError("disk full")

    monkeypatch.setattr("json.dump", boom)
    with __import__("pytest").raises(RuntimeError):
        export_trace(cfg, out, str(target))
    assert target.read_text(encoding="utf-8") == '{"old": true}'
    assert not tmp.exists()
