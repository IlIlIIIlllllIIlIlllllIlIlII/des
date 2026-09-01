"""梁场离散事件仿真（DES / simpy）包。

模块依赖：config -> model -> scenarios -> analyze -> main
          data / monitor 之间互不依赖，monitor 由 model 回调注入。
"""

from .config import (
    DEFAULT_DEMAND,
    DEFAULT_ROUTES,
    DurationSpec,
    RunConfig,
    ScenarioParams,
    StepDef,
    Triangle,
)
from .data import BeamItem, BeamDemand

__version__ = "0.1.0"

__all__ = [
    "DEFAULT_DEMAND",
    "DEFAULT_ROUTES",
    "DurationSpec",
    "RunConfig",
    "ScenarioParams",
    "StepDef",
    "Triangle",
    "BeamItem",
    "BeamDemand",
]