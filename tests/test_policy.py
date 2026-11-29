"""排队策略层：默认 FCFS、EDD 保留、认不出就硬错。"""
import pytest

from beamyard.policy import EddPolicy, QueuePolicy, make_policy


def test_default_is_fcfs():
    p = make_policy("fcfs")
    assert p.name == "fcfs"
    assert p.requires_priority is False
    # 空/None 也按默认处理，不静默改成别的策略
    assert make_policy("").name == "fcfs"
    assert make_policy(None).name == "fcfs"


def test_edd_keeps_priority_shape():
    p = make_policy("edd")
    assert p.name == "edd"
    assert p.requires_priority is True


def test_unknown_policy_is_hard_error():
    with pytest.raises(ValueError, match="未知排队策略"):
        make_policy("round_robin_later")
