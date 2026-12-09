"""梁场仿真 CLI。

用法示例：
    # 基线方案，30 次复现，文本报表 + 利用率图 + 甘特图
    python -m beamyard.main run -r 30 --seed 42 --plot --gantt --out results/ --export-json results/base.json

    # 台座数敏感性扫描 4..8，每档 20 次复现，对比箱线图
    python -m beamyard.main sweep -k beds -v 4 5 6 7 8 -r 20 --out results/sweep_beds.png

    # 从 TOML 配置加载
    python -m beamyard.main init-config config/base.toml    # 先生成模板
    python -m beamyard.main run --config config/base.toml -r 10

    # 用外部 CSV 需求计划 + 甘特图
    python -m beamyard.main run --demand-csv demand_br1.csv --gantt

    # 无 GUI 环境快速自检（C1 手工对照 / C2 容量不变量 / C5 watchdog）
    python -m beamyard.main selfcheck
"""
from __future__ import annotations

import argparse
import sys
from dataclasses import replace
from pathlib import Path

from .config import RunConfig, ScenarioParams, default_demand
from .data import load_demand_csv, validate_demand
from .scenarios import backfill_demand, recommend, run_scenario, run_scenario_grid, save_results

_CAPACITY_FIELDS = (
    "rebar_stations", "beds", "form_sets", "concrete_placers",
    "tension_jacks", "grout_machines", "gantry_cranes", "storage_capacity",
)

# CLI 参数名 -> ScenarioParams 字段
_CLI_OVERRIDES = (
    (("--rebar-stations",), "rebar_stations", int),
    (("-b", "--beds"), "beds", int),
    (("-f", "--form-sets"), "form_sets", int),
    (("--concrete-placers",), "concrete_placers", int),
    (("--tension-jacks",), "tension_jacks", int),
    (("--grout-machines",), "grout_machines", int),
    (("--gantries",), "gantry_cranes", int),
    (("-s", "--storage"), "storage_capacity", int),
    (("--install-start",), "install_start", float),
    (("--install-per-day",), "install_per_day", float),
    (("-r", "--replications"), "replications", int),
    (("--seed",), "seed", int),
)


def _coerce(value: str):
    try:
        return int(value)
    except ValueError:
        return float(value)


def _progress(done: int, total: int, label: str = "") -> None:
    sys.stderr.write(f"\r  复现 {done}/{total}  {label}\r")
    sys.stderr.flush()


def _load_base(args) -> RunConfig:
    cfg = None
    if getattr(args, "config", None):
        cfg = RunConfig.from_toml(args.config)
    elif (getattr(args, "scenario_path", None) or getattr(args, "process_path", None)
          or getattr(args, "demand_file", None)):
        # 三独立配置文件：scenario / process(工序) / demand(梁数与架梁计划)
        cfg = RunConfig.from_toml_split(
            scenario_path=getattr(args, "scenario_path", None),
            process_path=getattr(args, "process_path", None),
            demand_path=getattr(args, "demand_file", None),
        )
    if cfg is None:
        # 未显式指定 → 自动发现 config/ 下的独立配置文件（存在几个加载几个）
        paths = {k: f"config/{k}.toml" for k in ("scenario", "process", "demand")}
        found = [p for p in paths.values() if Path(p).exists()]
        if found:
            cfg = RunConfig.from_toml_split(
                scenario_path=paths["scenario"] if Path(paths["scenario"]).exists() else None,
                process_path=paths["process"] if Path(paths["process"]).exists() else None,
                demand_path=paths["demand"] if Path(paths["demand"]).exists() else None,
            )
            print(f"▶ 已自动加载配置：{', '.join(found)}", file=sys.stderr)
    if cfg is None:
        cfg = RunConfig(scenario=ScenarioParams())
    return cfg


def _apply_cli(cfg: RunConfig, args) -> RunConfig:
    kwargs: dict = {}
    if args.replications is not None:
        kwargs["replications"] = args.replications
    if getattr(args, "seed", None) is not None:
        kwargs["seed"] = args.seed
    if getattr(args, "demand_csv", None):
        dem = load_demand_csv(args.demand_csv)
        validate_demand(dem, cfg.routes)
        # `replace` 而不是手工重建：手工重建会把 lines/beam_types 之类的新字段
        # 悄悄丢掉，校验就形同虚设。
        cfg = replace(cfg, demand=dem)
    else:
        cfg = replace(cfg)
    if getattr(args, "out", None):
        Path(args.out).mkdir(parents=True, exist_ok=True)
    return cfg


def _finalize_cfg(cfg: RunConfig, args) -> RunConfig:
    kwargs: dict = {}
    for flags, field, _t in _CLI_OVERRIDES:
        val = getattr(args, field, None)
        if val is not None:
            kwargs[field] = val
    inst_s, inst_p = kwargs.get("install_start"), kwargs.get("install_per_day")
    if (inst_s is None) != (inst_p is None):
        raise SystemExit("--install-start 与 --install-per-day 必须同时给出")
    truck = args.truck_out
    if truck is not None:
        kwargs["truck_out"] = truck
    if args.completion is not None:
        kwargs["completion_event"] = args.completion
    if args.horizon is not None:
        kwargs["horizon"] = args.horizon
    if args.no_detail:
        kwargs["collect_detail"] = False
    if kwargs:
        cfg = replace(cfg, scenario=cfg.scenario.override(**kwargs))
    if cfg.scenario.replications < 1:
        raise SystemExit("replications 必须 >= 1")
    return cfg


# --------------------------------------------------------------------------
# run
# --------------------------------------------------------------------------

def cmd_run(args) -> int:
    cfg = _apply_cli(_load_base(args), args)
    cfg = _finalize_cfg(cfg, args)
    print(f"▶ 运行方案「{cfg.scenario.name}」× {cfg.scenario.replications} 次复现 "
          f"(seed={cfg.scenario.seed})，梁数={len(cfg.demand)} ...", file=sys.stderr)
    res = run_scenario(cfg, progress=_progress)
    sys.stderr.write("\n")

    out = getattr(args, "out", None) or "."
    Path(out).mkdir(parents=True, exist_ok=True)
    if getattr(args, "all", False):  # 一键：全部产物
        args.plot = args.util_curve = args.gantt = args.animate = True
        if not getattr(args, "export_json", None):
            args.export_json = str(Path(out) / "report.json")

    from .analyze import plot_gantt, plot_utilization, text_report

    report_txt = text_report(res, cfg)
    print(report_txt)
    # 文字报表始终落盘，保证 results/report.txt 每次运行都是最新
    report_path = Path(out) / "report.txt"
    report_path.write_text(report_txt, encoding="utf-8")
    print(f"▶ 报表 → {report_path}")
    if getattr(args, "plot", False):
        path = Path(out) / "utilization.png"
        plot_utilization([res], str(path), labels=cfg.scenario.resource_labels)
        print(f"▶ 利用率图 → {path}")
    if getattr(args, "util_curve", False):
        from .analyze import plot_utilization_curve
        path = Path(out) / "utilization_curve.png"
        plot_utilization_curve(res.rep_outputs[0], str(path),
                               caps=cfg.full_capacity_registry(),
                               labels=cfg.scenario.resource_labels)
        print(f"▶ 利用率-时间曲线 → {path}")
    if getattr(args, "gantt", False):
        if not res.rep_outputs[0].steps:
            print("  ⚠ 无 step 明细，甘特图跳过（需 collect_detail=True，或去掉 --no-detail）")
        else:
            order = [d.beam_id for d in cfg.demand]
            path = Path(out) / "gantt.png"
            plot_gantt(res.rep_outputs[0].steps, str(path), order=order,
                       max_beams=getattr(args, "max_gantt_beams", 60) or 60)
            print(f"▶ 甘特图 → {path}")
    if getattr(args, "animate", False):
        from .viz import render_animation, render_layout_animation
        rep0 = res.rep_outputs[0]
        if getattr(args, "gif_style", "layout") == "layout":
            path = Path(out) / "sim.gif"
            render_layout_animation(cfg, rep0, str(path),
                                    fps=args.gif_fps or 3,
                                    frames=args.gif_frames or 90,
                                    dpi=args.gif_dpi or 72)
            print(f"▶ 工序站位动画 → {path}")
        else:  # gantt
            if not rep0.steps:
                print("  ⚠ 无 step 明细，甘特动画跳过（需 collect_detail=True，或去掉 --no-detail）")
            else:
                path = Path(out) / "sim_gantt.gif"
                render_animation(cfg, rep0, str(path), fps=args.gif_fps or 3,
                                 frames=args.gif_frames or 90, dpi=args.gif_dpi or 72,
                                 max_beams=args.gif_max_beams or 60)
                print(f"▶ 甘特过程动画 → {path}")
    if getattr(args, "export_json", None):
        save_results([res], args.export_json)
        print(f"▶ 结果 JSON → {args.export_json}")
    if getattr(args, "export_trace", None):
        from .trace import export_trace
        export_trace(cfg, res.rep_outputs[0], args.export_trace)
        print(f"▶ 过程事件日志 → {args.export_trace}")
    return 0


# --------------------------------------------------------------------------
# sweep
# --------------------------------------------------------------------------

def cmd_sweep(args) -> int:
    base = _apply_cli(_load_base(args), args)
    base = _finalize_cfg(base, args)
    values = [_coerce(v) for v in args.values]
    if args.vary_key not in _CAPACITY_FIELDS:
        raise SystemExit(f"-k 仅支持容量字段：{_CAPACITY_FIELDS}")

    print(f"▶ 扫描 {args.vary_key} ∈ {values}，每档 {base.scenario.replications} 次复现 ...",
          file=sys.stderr)
    results = run_scenario_grid(base, args.vary_key, values, progress=None)
    sys.stderr.write("\n")

    for r in results:
        s = r.stats
        val = getattr(r.scenario, args.vary_key)
        due = s.meet_due_pct
        inst = s.meet_install_pct
        tail = f"   按期={due:.0%}" if due is not None else ""
        tail += f"   架梁={inst:.0%}" if inst is not None else ""
        print(f"  {args.vary_key}={val:<6} makespan(天)={s.mean/24:6.2f} "
              f"±{s.sd/24:.2f}   95%CI [{s.ci_lo/24:.2f}, {s.ci_hi/24:.2f}]   "
              f"p90={s.p90/24:6.2f}{tail}")

    dues = [d.due_h for d in base.demand if d.due_h is not None]
    due_h = max(dues) if dues else None
    winner = recommend(results, due_h)
    meet = winner.stats.meet_due_pct
    print(f"\n★ 推荐配置：{args.vary_key}={getattr(winner.scenario, args.vary_key)}"
          f"（p90={winner.stats.p90/24:.2f} 天"
          + (f"，按期率 {meet:.0%}" if meet is not None else "") + "）")

    from .analyze import plot_comparison

    out = getattr(args, "out", None)
    if out:
        Path(out).mkdir(parents=True, exist_ok=True)
        path = Path(out) / "comparison.png"
        plot_comparison(results, str(path))
        print(f"▶ 对比图 → {path}")
    if getattr(args, "export_json", None):
        save_results(results, args.export_json, extra_keys={"vary_key": args.vary_key})
        print(f"▶ 结果 JSON → {args.export_json}")
    return 0


# --------------------------------------------------------------------------
# init-config
# --------------------------------------------------------------------------

def cmd_init(args) -> int:
    cfg = RunConfig(scenario=ScenarioParams(), demand=default_demand())
    out_dir = args.path
    files = cfg.to_toml_split(out_dir)
    cfg.to_toml(Path(out_dir) / "base.toml")
    files.append(str(Path(out_dir) / "base.toml"))
    print(f"▶ 已生成配置模板（{len(files)} 个）：")
    for f in files:
        print(f"   - {f}")
    print("\n运行：")
    print("   python -m beamyard.main run \\")
    print("       --scenario  config/scenario.toml \\")
    print("       --process   config/process.toml \\")
    print("       --demand-file config/demand.toml")
    print("  （或合并视图：python -m beamyard.main run --config config/base.toml）")
    return 0


# --------------------------------------------------------------------------
# backfill-plan：由架梁计划倒推投产计划（release_time）
# --------------------------------------------------------------------------

def cmd_backfill(args) -> int:
    cfg = _load_base(args)
    if getattr(args, "demand_csv", None):
        dem = load_demand_csv(args.demand_csv)
        validate_demand(dem, cfg.routes)
        cfg = replace(cfg, demand=dem)
    factor = args.factor or 1.0
    iters = getattr(args, "iters", None) or 3
    print(f"▶ 倒排投产计划（基线=release全0满负荷实测×factor={factor}，迭代修正={iters}轮），"
          f"梁数={len(cfg.demand)} ...", file=sys.stderr)
    new_demand = backfill_demand(cfg, factor=factor, iters=iters)

    raw = args.out or "results/demand_backfilled.toml"
    out_path = Path(raw)
    if out_path.suffix != ".toml":          # --out 给了目录 → 拼默认文件名
        out_path = out_path / "demand_backfilled.toml"
    from .config import _build_demand_lines
    text = "\n".join([
        "# ============================================================",
        "# 倒排投产计划（backfill-plan 生成）：由架梁计划反推每片梁的投产时刻 release_time",
        "#   口径 release = max(0, install_h − 基线实测产成耗时(含排队)×factor)",
        "#   → 产成≈install_h，存梁缓冲最小化；晚架见命令输出验证",
        "# ============================================================",
        *_build_demand_lines(new_demand),
    ])
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(text, encoding="utf-8")
    print(f"▶ 倒排需求 → {out_path}")

    # 自动验证：用倒排需求跑 1 次，报晚架率/满足率
    import dataclasses
    vcfg = dataclasses.replace(cfg, demand=new_demand,
                               scenario=cfg.scenario.override(replications=1))
    res = run_scenario(vcfg, progress=None)
    s = res.stats
    tail = ""
    if getattr(s, "meet_install_pct", None) is not None:
        tail += f"，架梁满足率={s.meet_install_pct:.0%}"
    if getattr(s, "meet_due_pct", None) is not None:
        tail += f"，按期率={s.meet_due_pct:.0%}"
    print(f"▶ 验证（1 次复现）：makespan={s.mean / 24:.2f} 天，p90={s.p90 / 24:.2f} 天{tail}")
    print("\n使用（同一套 scenario/process，换倒排 demand）：")
    print("   python -m beamyard.main run \\")
    print("       --scenario config/scenario.toml \\")
    print("       --process  config/process.toml \\")
    print(f"       --demand-file {out_path} --gantt")
    return 0


# --------------------------------------------------------------------------
# selfcheck（无 pytest 的快速自检：C1 手工对照 / C2 容量不变量 / C5 watchdog）
# --------------------------------------------------------------------------

def cmd_selfcheck(args) -> int:
    print("▶ 自检 C1：单梁常数节拍 makespan == 工序时长之和 ...")
    from .config import StepDef, Triangle
    from .monitor import OverCapacityError, resource_stats
    from .scenarios import completion_stats

    const_route = {
        "B32": (
            StepDef("rebar", 10, acquire=("rebar_station",)),
            StepDef("formwork", 10, acquire=("bed", "form"), hold=("bed", "form")),
            StepDef("pour", 5, acquire=("concrete_placer",)),
            StepDef("cure", 48),
            StepDef("strip", 6, release=("bed", "form")),
            StepDef("tension", 8, acquire=("tension_jack",)),
            StepDef("grout", 6, acquire=("grout_machine",)),
            StepDef("move", 1, acquire=("gantry", "storage"), hold=("storage",)),
            StepDef("load", 1, release=("storage",), acquire=("gantry",),
                    release_at="start"),
        ),
    }
    from .data import BeamItem
    from .model import SimulationEngine
    one = RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=False,
                                horizon=None, completion_event="ship"),
        routes=const_route,
        demand=(BeamItem("B1", "B32"),),
    )
    out = SimulationEngine(one).run_replication(0)
    expect = sum(s.process_time for s in const_route["B32"]
                 if isinstance(s.process_time, (int, float)))
    got = out.makespan_h
    assert abs(got - expect) < 1e-9, f"C1 失败：expect {expect}, got {got}"
    prod = out.beam_times[0][1]
    assert abs(prod - (expect - 1.0)) < 1e-9, \
        f"C1 失败：产成(移梁完成)应为 {expect - 1:g}h，got {prod:g}h"
    print(f"   ✓ makespan(装车完工)={got:g}h == 工序之和 {expect:g}h；"
          f"产成(移梁完)={prod:g}h == 除装车外之和 {expect - 1:g}h")

    # C2：占用峰值不超容量（聚合时自动断言）
    print("▶ 自检 C2：资源并发占用 ≤ 容量（正常配置） ...")
    ok_cfg = RunConfig(
        scenario=ScenarioParams(replications=1, collect_detail=False),
        demand=default_demand(n_b32=6, n_t24=4),
    )
    out2 = SimulationEngine(ok_cfg).run_replication(0)
    assert len(out2.beam_times) == 10
    print(f"   ✓ 10 片梁全部完成，makespan={out2.makespan_h:.1f}h")

    # C5：极端压力（1 台座 / 1 存梁位 / 1 龙门吊 / 不装车）应触发 watchdog 而非卡死
    print("▶ 自检 C5：1台座+1存梁位+不装车 → 期望 watchdog 捕获（非挂死） ...")
    from .model import ModelTimeoutError
    stressed = RunConfig(
        scenario=ScenarioParams(
            name="stress", beds=1, form_sets=1, storage_capacity=1, gantry_cranes=1,
            truck_out=False, replications=1, collect_detail=False,
        ),
        demand=default_demand(n_b32=30, n_t24=0),
    )
    try:
        SimulationEngine(stressed).run_replication(0)
        raise AssertionError("C5 失败：本应触发 watchdog 却没有")
    except ModelTimeoutError as e:
        print(f"   ✓ watchdog 触发：{e}")
    except Exception as e:
        raise AssertionError(f"C5 失败（错误类型不符，应为 ModelTimeoutError）：{e!r}") from e

    print("▶ 全部自检通过")
    return 0


# --------------------------------------------------------------------------
# 主入口
# --------------------------------------------------------------------------

def cmd_check_trace(args) -> int:
    """校验 trace：资源超容 / 同工位叠梁 / 同载体叠梁。"""
    from .trace_check import check_trace_file, issue_lines

    issues = check_trace_file(args.trace)
    if not issues:
        print(f"✓ trace 校验通过：{args.trace}")
        return 0
    print(f"✗ {args.trace} 发现 {len(issues)} 条违规：")
    for line in issue_lines(issues, args.max):
        print(line)
    return 1


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="beamyard",
        description="梁场离散事件仿真（DES / simpy）",
    )
    sub = p.add_subparsers(dest="cmd", required=True)

    r = sub.add_parser("run", help="运行单个方案")
    r.add_argument("--config", help="合并 TOML 配置路径（三节一体，与下面三文件二选一）")
    r.add_argument("--scenario", dest="scenario_path", help="资源数量配置 TOML（[scenario]）")
    r.add_argument("--process", dest="process_path", help="施工工序流程配置 TOML（[[routes.…]]）")
    r.add_argument("--demand-file", dest="demand_file",
                   help="梁数与架梁计划配置 TOML（[[demand]] 及 [install]）")
    for flags, field, t in _CLI_OVERRIDES:
        r.add_argument(*flags, type=t, help=f"覆盖 {field}")
    r.add_argument("--demand-csv", dest="demand_csv", help="需求计划 CSV（可选）")
    r.add_argument("--truck-out", dest="truck_out", action="store_true",
                   help=argparse.SUPPRESS)
    r.add_argument("--no-truck-out", dest="truck_out", action="store_false",
                   help="不装车运出（存梁位不释放）")
    r.add_argument("--completion", choices=("storage", "ship"), help="完工口径")
    r.add_argument("--horizon", type=float, help="统计窗口(小时)，默认=完工时间")
    r.add_argument("--no-detail", dest="no_detail", action="store_true",
                   help="不记录 step 明细（省内存，禁甘特图）")
    r.add_argument("--all", action="store_true",
                   help="一键输出全部产物：报表 + 利用率图 + 曲线 + 甘特图 + 动画 + JSON")
    r.add_argument("--plot", action="store_true", help="输出资源利用率图")
    r.add_argument("--util-curve", action="store_true",
                   help="输出各资源利用率随时间变化曲线 PNG")
    r.add_argument("--gantt", action="store_true", help="输出甘特图")
    r.add_argument("--animate", action="store_true",
                   help="输出模拟过程 GIF 动画（out/sim.gif）")
    r.add_argument("--gif-style", dest="gif_style", choices=("layout", "gantt"),
                   default="layout",
                   help="动画版式：layout=工序站位图(默认，资源一格显示占用梁号) / "
                        "gantt=甘特+资源通道（需 collect_detail=True）")
    r.add_argument("--gif-fps", dest="gif_fps", type=int, default=3,
                   help="GIF 播放速度(帧/秒)，越小越慢；默认 3，快看用 6~12")
    r.add_argument("--gif-frames", dest="gif_frames", type=int, default=90,
                   help="动画帧数（默认 90；帧数大内存高，Pillow 全帧驻留）")
    r.add_argument("--gif-dpi", dest="gif_dpi", type=int, default=72)
    r.add_argument("--gif-max-beams", dest="gif_max_beams", type=int, default=60)
    r.add_argument("--max-gantt-beams", dest="max_gantt_beams", type=int, default=60)
    r.add_argument("--export-json", help="导出结果 JSON 路径")
    r.add_argument("--export-trace", dest="export_trace",
                   help="导出过程事件日志 JSON（供游戏引擎渲染，首个复现）")
    r.add_argument("--out", help="输出目录")
    r.set_defaults(truck_out=None, replications=None, seed=None, horizon=None, no_detail=False, completion=None)
    r.set_defaults(func=cmd_run)

    sw = sub.add_parser("sweep", help="参数扫描（多个方案对比 + 推荐）")
    sw.add_argument("--config")
    sw.add_argument("--scenario", dest="scenario_path")
    sw.add_argument("--process", dest="process_path")
    sw.add_argument("--demand-file", dest="demand_file")
    sw.add_argument("--demand-csv", dest="demand_csv")
    sw.add_argument("-k", "--vary-key", required=True, choices=_CAPACITY_FIELDS)
    sw.add_argument("-v", "--values", nargs="+", required=True)
    for flags, field, t in _CLI_OVERRIDES:
        sw.add_argument(*flags, type=t, help=f"覆盖 {field}")
    sw.add_argument("--completion", choices=("storage", "ship"))
    sw.add_argument("--truck-out", dest="truck_out", action="store_true", default=None)
    sw.add_argument("--out")
    sw.add_argument("--export-json")
    sw.set_defaults(horizon=None, no_detail=False)
    sw.set_defaults(func=cmd_sweep)

    ic = sub.add_parser("init-config", help="生成三个独立 TOML 配置模板目录（scenario/process/demand）")
    ic.add_argument("path", nargs="?", default="config",
                    help="输出目录（默认 ./config）")
    ic.set_defaults(func=cmd_init)

    bf = sub.add_parser("backfill-plan",
                        help="由架梁计划倒推投产计划（生成倒排 demand.toml + 自动验证晚架率）")
    bf.add_argument("--config")
    bf.add_argument("--scenario", dest="scenario_path")
    bf.add_argument("--process", dest="process_path")
    bf.add_argument("--demand-file", dest="demand_file")
    bf.add_argument("--demand-csv", dest="demand_csv")
    bf.add_argument("--factor", type=float, default=1.0,
                    help="提前量安全系数：基线产成耗时×factor 作为 lead（默认 1.0，越大投产越早）")
    bf.add_argument("--iters", type=int, default=3,
                    help="迟到修正迭代轮数（默认 3；FCPS 下 3 轮可收敛，越大越稳但更慢）")
    bf.add_argument("--out", default="results/demand_backfilled.toml",
                    help="输出 demand.toml 路径或目录（默认 results/demand_backfilled.toml）")
    bf.set_defaults(func=cmd_backfill)

    sc = sub.add_parser("selfcheck", help="无 pytest 的快速自检（C1/C2/C5）")
    sc.set_defaults(func=cmd_selfcheck)

    ct = sub.add_parser("check-trace",
                        help="校验 trace：资源超容 / 同工位叠梁 / 同载体叠梁")
    ct.add_argument("trace", help="trace.json 路径")
    ct.add_argument("--max", type=int, default=20, help="最多打印条数（默认 20）")
    ct.set_defaults(func=cmd_check_trace)
    return p


def main(argv=None) -> int:
    try:  # Windows 控制台 utf-8
        sys.stdout.reconfigure(encoding="utf-8")
        sys.stderr.reconfigure(encoding="utf-8")
    except Exception:
        pass
    p = build_parser()
    args = p.parse_args(argv)
    try:
        return args.func(args)
    except KeyboardInterrupt:
        print("\n已中断", file=sys.stderr)
        return 130


if __name__ == "__main__":
    raise SystemExit(main())