"""trace 自检：资源超容 / 同工位叠梁 / 同载体叠梁。

重点不是"资源账本上写了谁"，而是**梁实际在哪**：
xx 2026-12-09 t=183 的 003/004 叠位，003 已经释放了 form4，但梁还停在
form4；只有从 load_* 事件还原位置才能抓到。
"""
from __future__ import annotations

import json

from beamyard.trace_check import check_trace, check_trace_file


def _trace(events, caps=None, beams=("B-001", "B-002", "B-003")):
    return {
        "meta": {
            "beams": [{"id": b} for b in beams],
            "resources": {k: {"cap": v} for k, v in (caps or {}).items()},
        },
        "events": events,
    }


def _kinds(issues):
    return [(i.kind, i.key, round(i.start, 6), round(i.end, 6), i.beams, i.limit)
            for i in issues]


def test_resource_over_capacity():
    ev = [
        {"t": 0, "type": "occ_acquire", "resource": "form4", "beam": "B-001"},
        {"t": 1, "type": "occ_acquire", "resource": "form4", "beam": "B-002"},
        {"t": 2, "type": "occ_release", "resource": "form4", "beam": "B-001"},
        {"t": 3, "type": "occ_release", "resource": "form4", "beam": "B-002"},
    ]
    issues = check_trace(_trace(ev, {"form4": 1}))
    assert _kinds(issues) == [
        ("resource", "form4", 1.0, 2.0, ("B-001", "B-002"), 1)]


def test_zero_length_acquire_release_is_not_overlap():
    """到站即释放（acquire/release 同一刻）不应报超容。"""
    ev = [
        {"t": 0, "type": "occ_acquire", "resource": "form4", "beam": "B-001"},
        {"t": 0, "type": "occ_release", "resource": "form4", "beam": "B-001"},
        {"t": 1, "type": "occ_acquire", "resource": "form4", "beam": "B-002"},
        {"t": 2, "type": "occ_release", "resource": "form4", "beam": "B-002"},
    ]
    assert check_trace(_trace(ev, {"form4": 1})) == []


def test_same_node_two_different_beams_is_flagged():
    """003 的整梁 + 004 的子骨架同时停在 form4 —— t=183 的真实形态。"""
    ev = [
        {"t": 0, "type": "load_placed", "load": "B-001", "node": "form4"},
        {"t": 5, "type": "load_placed", "load": "B-002:art_top", "node": "form4"},
        {"t": 10, "type": "load_attached", "load": "B-001", "carrier": "pallet1"},
        {"t": 10, "type": "load_consumed", "load": "B-002:art_top"},
    ]
    issues = check_trace(_trace(ev, {"form4": 1}))
    # 前半段只多了一个不同的梁；10h 后 001 上车、002 子骨架被消耗，重叠结束。
    assert _kinds(issues) == [
        ("node", "form4", 5.0, 10.0, ("B-001", "B-002"), 1)]


def test_same_beam_main_and_artifact_do_not_overlap():
    ev = [
        {"t": 0, "type": "load_placed", "load": "B-001", "node": "form4"},
        {"t": 1, "type": "load_placed", "load": "B-001:art_top", "node": "form4"},
        {"t": 2, "type": "load_consumed", "load": "B-001:art_top"},
    ]
    assert check_trace(_trace(ev, {"form4": 1})) == []


def test_storage_cap_two_allows_two_layers_but_not_three():
    ev = [
        {"t": 0, "type": "load_placed", "load": "B-001", "node": "storage3"},
        {"t": 1, "type": "load_placed", "load": "B-002", "node": "storage3"},
        {"t": 2, "type": "load_placed", "load": "B-003", "node": "storage3"},
        {"t": 10, "type": "beam_shipped", "beam": "B-001"},
        {"t": 10, "type": "beam_shipped", "beam": "B-002"},
        {"t": 10, "type": "beam_shipped", "beam": "B-003"},
    ]
    issues = check_trace(_trace(ev, {"storage3": 2}))
    assert len(issues) == 1
    issue = issues[0]
    assert (issue.kind, issue.key, issue.start, issue.end, issue.limit) == \
        ("node", "storage3", 2.0, 10.0, 2)
    assert set(issue.beams) == {"B-001", "B-002", "B-003"}


def test_shipped_beam_no_longer_occupies_storage():
    ev = [
        {"t": 0, "type": "load_placed", "load": "B-001", "node": "storage3"},
        {"t": 5, "type": "beam_shipped", "beam": "B-001"},
        {"t": 5, "type": "load_placed", "load": "B-002", "node": "storage3"},
        {"t": 10, "type": "beam_shipped", "beam": "B-002"},
    ]
    assert check_trace(_trace(ev, {"storage3": 1})) == []


def test_same_carrier_two_beams_is_flagged():
    ev = [
        {"t": 0, "type": "load_attached", "load": "B-001", "carrier": "gantry"},
        {"t": 1, "type": "load_attached", "load": "B-002", "carrier": "gantry"},
        {"t": 2, "type": "load_detached", "load": "B-001", "node": "form4"},
        {"t": 3, "type": "load_detached", "load": "B-002", "node": "form4"},
    ]
    issues = check_trace(_trace(ev, {"form4": 1}))
    assert [(i.kind, i.key, i.start, i.end) for i in issues] == \
        [("carrier", "gantry", 1.0, 2.0)]


def test_missing_resources_meta_skips_capacity_rule():
    """老 trace 没有 [resources] 表时，不拿 1 当容量瞎判。"""
    ev = [
        {"t": 0, "type": "occ_acquire", "resource": "form4", "beam": "B-001"},
        {"t": 1, "type": "occ_acquire", "resource": "form4", "beam": "B-002"},
    ]
    assert check_trace(_trace(ev)) == []


def test_check_trace_file(tmp_path):
    p = tmp_path / "trace.json"
    p.write_text(json.dumps(_trace([
        {"t": 0, "type": "load_placed", "load": "B-001", "node": "form4"},
        {"t": 1, "type": "load_placed", "load": "B-002", "node": "form4"},
        {"t": 10, "type": "beam_shipped", "beam": "B-001"},
        {"t": 10, "type": "beam_shipped", "beam": "B-002"},
    ], {"form4": 1}), ensure_ascii=False), encoding="utf-8")
    issues = check_trace_file(p)
    assert len(issues) == 1 and issues[0].key == "form4"
