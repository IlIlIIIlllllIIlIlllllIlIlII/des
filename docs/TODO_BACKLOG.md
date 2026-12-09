# TODO：全项目未实现功能盘点

> **盘点日期**：2026-12-08
> **代码基线**：`main` @ `31b3559`（工作区干净）
>
> 本文件只记录**当前仍未实现 / 部分实现 / 明确暂缓**的功能项；已落地能力见 §7，
> 避免按旧文档重复排期。每项的权威细节在「依据」列的文件里，本文件只做索引与勾选。
>
> **当前现场主线是 `projects/xx`**（4 线 / 900 片 / 42 站）；TJ2 是此前
> 12 线 / 7,231 片的规模化验证案例，相关项见 §2，不是当前现场的阻塞项。
>
> **状态标记**：☐ 未开始 · ◐ 部分完成 / 有欠账 · ⏸ 已搁置 · ⛔ 明确不做
>
> **维护约定**：做完一项把状态改成 ✅ 并补上日期 / 提交号；**不要直接删行**，
> 保留盘点历史。

---

## 0. 建议的推进顺序

| 顺序 | 事项 | 理由 |
|---|---|---|
| P0 | M02 · 产成口径显式化 `produces` | 1–2 天；消除“改步名 makespan 翻倍且 exit 0”的假绿灯，也是实况续跑的地基 |
| P1 | X01 · xx 30m 箱梁线资源扩容扫描 | 500 片共用 1 套胎架是 50.7 个月的主因；先量化“加什么、省多少个月” |
| P2 | M01 · 实况续跑 | 3–5 周；必须在 M02 之后，先做引擎状态可读写，再做 UI |
| 并行 | C01–C07、R01–R08、X07/X08 | 工艺配置、回放分析与 xx 的瓶颈可视化 |
| 按需 | J01/J02/J04 · 通用 Excel 导入 / 型规格 / 数量分配 UI | 对 xx 也有用，但不是当前最大瓶颈 |
| 暂不 | M03 · L01 养护饥荒模型修复 | 2026-12-08 已明确搁置；当前 xx 布局已改单棚绕开，要做时从 `docs/L01_CURE_STARVATION.md` §6 选路 |

> 注意：`docs/项目现状汇报与后续开发计划.md`（2026-11-22）里的路线图已部分过期——
> P3 多梁型、P5 班组/设备站已落地，P4 的前置条件已基本具备但仍未启动。
> TJ2 的 Batch 7/9 是规模化验证案例的后续项，不是 xx 当前主线的阻塞项。

---

## 0.1 xx 项目专项（当前现场主线）

> 当前现场：`projects/xx`（4 线 / 4 型 / 900 片 / 42 站 / 15 次运行）。
> 最新 run：`projects/xx/xx/runs/2026-12-08-212151`，makespan 1,520.66 天 ≈ 50.7 个月。

| ID | 事项 | 状态 | 现状 / 缺口 | 依据 |
|---|---|---|---|---|
| X01 | **30m 箱梁线资源扩容扫描** | ☐ | 500 片共用 1 套顶/底板胎架：胎架 99%、平均等待 18,111 h、平均队长 248 片；钢筋班组/养护棚也 99%。需扫描“加胎架 / 加养护棚 / 加钢筋班组 / 拆 L01”的组合收益 | 最新 `report.txt` §资源利用率 / §瓶颈 Top3 |
| X02 | **L01 双养护棚路径问题（历史）** | ⏸ | 12-08 上午 trace（`2026-12-08-095258`）中 106 在模板位停 28,460 h；当前布局 L01 已只保留一座养护棚绕开；模型公平性修复暂缓 | `docs/L01_CURE_STARVATION.md` |
| X03 | **架梁计划 / `install_h`** | ☐ | xx 未配置 `install_h`，makespan 是入存梁；`meet_install_pct=null`，报表“逾期 0”不代表满足架梁 | 最新 `report.json`（`completion.meet_install_pct`） |
| X04 | **多复现置信区间** | ☐ | 当前 n=1，无置信区间；正式验收建议 `-r 10` 以上，输出 p10/p50/p90 与满足率 | 最新 `report.txt`（n=1） |
| X05 | **xx 需求导入 / 维护** | ☐ | 当前 4 行需求手工录入；需求变化或换项目要手改 `demand.json`；通用 Excel UI 见 J01 | `projects/xx/demand.json` |
| X06 | **40m T 梁起重吨位** | ☐ | 40m 单 T 100 片；吨位未参与调度，可能低估吊装瓶颈（与 M10 同一能力） | `projects/xx/demand.json`；M10 |
| X07 | **回放瓶颈分析** | ◐ | 已有浮卡与利用率曲线；缺队长 / 等待曲线、按线分组、曲线交互，难以直接定位 L01 排队 | R01–R05 |
| X08 | **多方案资源对比** | ◐ | 已有 15 次 run 与跨方案对比表，但“加资源”方案靠手工建；扫描结果需自动生成并对比 | `run_compare_dialog`；X01 |

---

## 1. 仿真模型层（M）

| ID | 事项 | 状态 | 现状 / 缺口 | 依据 |
|---|---|---|---|---|
| M01 | **实况续跑**：从 T 时刻现场实况 + 新工效推算剩余工程 | ☐ | 引擎的 `held`/`bound`、工序下标、剩余时长、SimPy 排队均不可读写；代码中无 `EngineState`、`--export-state`、`--resume-state`。这是文档公认的最大业务缺口 | `godot/TODO.md` §12；报告 P2 |
| M02 | **产成口径显式化 `produces`** | ✅ 2026-12-09 | 已落地：`StepDef.produces` + TOML 往返；craft 编译器在入存梁 `move` 步写 `produces=true`；`model.py` 优先读字段，老路线无该字段时仍按 `step.name == "move"` 兜底。测试：`tests/test_produces.py` | `godot/TODO.md` §16；报告 P1 |
| M03 | **L01 单轨环养护饥荒的模型修复** | ⏸ | 已定位：`form4 → cure4 → pallet6 → cure5` 串列，`_clear_range()` 无 FIFO，长程请求被短程搬运饿死（106 在模板位停 28,460 h）。显示层假等待已修，**模型层未改**；**当前 xx 布局 L01 已只保留一座养护棚绕开该场景**；候选修法 A/B/C 已留档 | `docs/L01_CURE_STARVATION.md` |
| M04 | **单轨 first-reachable 阻挡** | ☐ | 载梁台座没有“第一个可达空位、等挡路站”的规则；当前每线一模板一养护棚，候选组退化为单点，问题被掩盖 | `docs/PLAN_PALLET_RETURN.md` §6.1；`godot/TODO.md` §36 |
| M05 | **吊运空台车换线（`reposition`）** | ☐ | 后端 `move` 只能移动“载着梁的 mover”；空台车回程仍按沿环空驶近似，龙门吊真实瓶颈被低估 | `godot/scripts/claude/config_fallback.gd:2294`；`TODO.md` §2 |
| M06 | **载重 / 空载换向时间区分** | ☐ | 每端只有一个换向时长，载梁换向与空车回程共用 | `godot/TODO.md` §5 |
| M07 | **多荷载语义**：骨架并入梁、内模板装入 / 取出 | ◐ 2026-12-09 | C1/C2 已落地：梁可有多个 `Load`（`produces_loads`/`load`/`consumes_loads`），trace v7 带 `load_created/consumed` 与 `meta.artifacts`；并行分支按输入顺序逐个入模、逐胎架释放，`assemble` 并入主梁；C2 让第一个骨架在自己的分支里先拿台座/模板、吊入、放胎架（`hand_off_bound` 交回主路线），模板没好时胎架继续占用、班组已释放；回放按站点格位/龙门吊乘客画子骨架。**未做**：`LoadKindDef`/`MoverDef.mode/retains` 能力校核、内模装入/取出、多模板位下的动态 `assemble.at` | `beamyard/model.py`；`godot/scripts/claude/craft_flow_compiler.gd`；`godot/scripts/trace/trace_doc.gd` |
| M08 | **共享轨道段前端产出** | ☐ | 后端 `TrackDef.shared` 已实现并有测试；生成器只保留序列化分支，实际永不产出 `shared=true` | `godot/TODO.md` §3 |
| M09 | **换型**：同线多阶段、换模停机、阶段依赖 | ☐ | MVP 一条线只允许一种梁长/截面；同线混规格直接硬错，换型时间只能用 `release_time` 近似 | `docs/MVP_MULTITYPE.md` §1/§7 |
| M10 | **起重吨位匹配**（10T/60T/80T/100T 与单梁重） | ☐ | 代码中无吨位概念；用户已定后续单独立项 | `docs/TJ2_STATUS.md` §6 |
| M11 | **跨工区台座共享 / 停车区** | ☐ | 台座池按“同工区 + 同规格”切，跨区共享与跨区调度未建模 | `docs/PALLET_RETURN.md` §7 |
| M12 | **模板清理（资源释放后任务）** | ⏸ | 2026-12-09 明确先不做。现状：拆模后台座载梁开到养护位才 `release_form`（`release_slots` 只放模板位），下一片梁随即可以安装模板；缺“模板位释放后仍不可用 clean_h 小时”的资源后处理机制。要做时：资源属性 `clean_h`，释放时把句柄交给后台清理任务（可再占清理班组），本梁继续养护、下一片在模板位 acquire 处等；trace 需加清理事件并升版本。影响模板有效容量，模板利用率高的线才会明显改 makespan | 本轮讨论（2026-12-09）；`godot/scripts/claude/craft_flow_compiler.gd` 的 `release_form` |
| M13 | **内模回存（工装释放后回存）** | ⏸ | 2026-12-09 明确先不做。现状：内模未建模为独立资源，随模板位/外模一套周转。要做时先按容量做 `return_h` 后台任务（不占梁路线）；若回放要显示“内模被搬回存放处”，需把内模做成可移动资产（M07 延伸）。当前 xx 未建模内模资源，先补资源优先级更高 | 本轮讨论（2026-12-09） |
| M14 | **方案总评 P3：what-if / 卡点链可视化 / 项目级最佳方案** | ⏸ | 2026-12-09 明确 P1/P2 先做、P3 后置。P1/P2 已落地：`beamyard/evaluate.py` + `report.json.evaluation` + `report.txt` 总评段；回放「总评…」弹窗、试运行 toast、对比表总评/可读卡点列。P3 内容：对 Top 卡点自动跑“容量 +1”对比（给实测节省天数）、卡点链图、项目级跨方案汇总/推荐 | `beamyard/evaluate.py`；`godot/scenes/workbench/scheme_summary_dialog.gd`；本轮讨论（2026-12-09） |

---

## 2. 多梁型平台 / TJ2 规模化验证（J，非当前现场主线）

> TJ2 是 12 线 / 3 区 / 7,231 片的规模化验证案例，**不是 xx 当前现场**。
> 下列项按平台需要排期：J01/J02/J04 对 xx 也有用；J03/J06/J08 属 TJ2 专项，
> 不阻塞 xx 的资源扩容与实况续跑。

| ID | 事项 | 状态 | 现状 / 缺口 | 依据 |
|---|---|---|---|---|
| J01 | **通用 Excel 导入界面（Batch 7）** | ☐ | 只有 `python -m beamyard.import_xlsx` CLI；Godot 侧无任何 `xlsx` 引用。缺 `xlsx→grid`、粘贴 / Excel 入口、长表 / 矩阵 / 产线排产三种映射、profile 保存 | `docs/TJ2_STATUS.md` §6 |
| J02 | **梁型规格的独立界面** | ☐ | 模板位规格可在布局属性面板设置；**型上的 `length_m/section/mold` 仍只能 Excel 导入或手改 `<项目>/demand.json` 的 `types[]`** | `docs/MVP_MULTITYPE.md` §7.3 |
| J03 | **严格 25 片/月 ±15% 标定（Batch 9，TJ2 专项）** | ☐ | 软线 20.1–21.2，软闸（25% 下限）过，`TJ2_STRICT_RATE=1` 不绿；需要真实节拍 / 资源数，或把 25 当设计目标 | `docs/TJ2_STATUS.md` §4/§6 |
| J04 | **多线规格数量分配 UI** | ◐ | `spec_qty` 是权威，但只有状态栏“待分配 N 片”；没有按线分配编辑控件，生成仍按各线 `qty`。总量自动分配明确留给后续 | `godot/TODO.md` §36 |
| J05 | **回放分组打磨** | ☐ | 当前是“颜色分组 + 行内标注”；可折叠「区 → 线 → 梁」树、监视器按 `resource_meta` 分组都没有 | `docs/TJ2_STATUS.md` §6 |
| J06 | **真实 TJ2 trace v7 导出（TJ2 专项）** | ☐ | 体量大未导出；v7 只在 `raceway_demo`、小夹具与多产出物单测验证过 | `docs/TJ2_STATUS.md` §6 |
| J07 | **存梁滞留 / 架梁节奏（TJ2 配置）** | ◐ | 引擎支持 `wait_until='install'`，但 TJ2 当前 `install_h` 不设，梁入存梁即放行；30% 存梁容量未参与。xx 另见 X03 | `docs/TJ2_STATUS.md` §6 |
| J08 | **TJ2 文档同步** | ☐ | 计划文件仍写“每线 1 模板 / 3 养护位”，实际已标定为 2 / 4；“29 个月”应改为 L09 的 40.56 个月 | `docs/TJ2_STATUS.md` §6 |

---

## 3. 工艺配置（Craft UI，C）

| ID | 事项 | 状态 | 现状 / 缺口 | 依据 |
|---|---|---|---|---|
| C01 | 自动搬运 / 等待 / 释放的**灰色只读行**在 UI 显示 | ☐ | 编译器已经会插 `pallet_to_form` / `pallet_to_cure` / 卸存梁 / 等架梁 / 装车，UI 只有一句说明，用户看不到它们插在哪 | `godot/TODO.md` §36 |
| C02 | 跨线复制的**目标产线弹层** | ☐ | 现在要展开目标线再「从已有流程复制」，没有“一键复制并选目标线” | `godot/TODO.md` §36 |
| C03 | **共享流程的分配管理** | ☐ | 数据结构支持同一 `flow.id` 被多条线共享，但 UI 没有“把某条已有流程分配给另一条线”的选择器，只能复制新流程 | `godot/TODO.md` §36 |
| C04 | **固定台座 / 外模快拆线 / 任意换线路径的流程编译器** | ☐ | 第一版只支持 `flexible_ring` 移动台座流水线；外模线直接报错并建议用兜底 / AI | `godot/scripts/claude/craft_flow_compiler.gd:5-7`；`TODO.md` §36 |
| C05 | **流程模板库 / 另存为模板** | ☐ | 可以从已有流程复制，但没有独立的模板清单与命名管理 | `godot/TODO.md` §36 |
| C06 | 旧 `process_times` / `type_process_times` 的层级树编辑入口 | ☐ | 已从 UI 移除，仅保留给未分配流程的兜底链；没有按工序名覆盖的编辑入口 | `godot/TODO.md` §36 |
| C07 | 回放中的**跨线台座重定位** | ☐ | 仍表现为瞬移；仿真数字不受影响，需补 0h 移动事件或按龙门吊轨迹画 | `godot/TODO.md` §36 |
| C08 | **并行分支内多步骤**（如“顶板加工→顶板绑扎”“底板加工→底板绑扎”） | ⏸ | 2026-12-09 明确先放着。正确结构是**一个 fork、两个 branch、每个 branch 是步骤列表**，分支内串行、分支间并行；后端 `parallel[型][分支]` 已是 `RouteStep` 列表，**不用改引擎**。缺口在前端：`CraftStep` 没有 `branch`/分支内顺序，`_branch_step` 每个分支只生成一个 `RouteStep`，`parallel_runs()` 把连续同组行当成分支。要做的改动：`craft.json` 加 `branch` + 分支内序号（兼容旧文件）、编译器按 `(group,branch)` 分组保序、UI 行表加分支标签/两栏。备选的“两个 fork 中间 join”现在就能表达，但有屏障（两个加工都完成才开始绑扎），不建议当长期方案。顶/底骨架要各自有位置仍需 M07 多荷载 | 本轮讨论（2026-12-09）；`godot/scripts/claude/craft_flow_compiler.gd`、`godot/scripts/data/craft_step.gd` |

---

## 4. 回放 / 监视器 / 对比（R）

| ID | 事项 | 状态 | 现状 / 缺口 | 依据 |
|---|---|---|---|---|
| R01 | 曲线交互：缩放 / 平移 / y 轴自适应 / 多资源叠加 | ☐ | 明确未做；当前只是“整条曲线 + 前缀顶点色 + 游标” | `godot/PLAN_monitors.md` §9 |
| R02 | 柱状卡滚动平均与“已播部分” | ☐ | 明确未做；滚动平均与报表口径尚未统一 | `godot/PLAN_monitors.md` §9 |
| R03 | 利用率以外的指标曲线（队长、平均 / p95 等待、走行里程） | ☐ | 明确未做 | `godot/PLAN_monitors.md` §9 |
| R04 | 多线并排视觉偏移 | ☐ | 同轨多条前进线仍重叠 | `godot/TODO.md` §7 |
| R05 | “服务”与“地点”分离 | ◐ | `replay_panel.gd:609` 仍把 `rebar_crew` 映射进钢筋加工站格位，班组“在服务哪片梁”的信息会被位置语义吞掉 | `godot/TODO.md` §8；`godot/scenes/workbench/replay_panel.gd:609` |
| R06 | 对比表的**“口径”列**（`completion_event`） | ☐ | 现有列只有 方案 / 时刻 / 站数 / makespan / 满足率 / 产能 / 瓶颈 / 最慢线；不同口径的 run 会混比 | `godot/scenes/workbench/run_compare_dialog.gd:24` |
| R07 | 项目 / 方案改名 | ☐ | 当前不可改（报告标 L2）；后续未见实现记录 | `docs/项目现状汇报与后续开发计划.md` §3.2.1 |
| R08 | 旧 `results/<名>/trace.json` 的显式迁移 | ◐ | 有旧项目收进“方案1”的提示；旧 `results/` 回放的显式迁移与 toast 未做（`PLAN_project` 切片 5 可选未做） | `godot/PLANS.md`；`docs/项目现状汇报与后续开发计划.md` §3.2.1 |

---

## 5. 工程保障（E）

| ID | 事项 | 状态 | 现状 / 缺口 | 依据 |
|---|---|---|---|---|
| E01 | `test_viewer` 缺 trace 时 `VIEWER SKIP` + exit 0 | ☐ | 跑全量回归时“看着像通过、其实什么都没跑”；报告标记待定性 | `godot/tests/test_viewer.gd` |
| E02 | headless 脚本解析失败会挂死 | ☐ | `extends SceneTree` 脚本解析错误时 `quit()` 不执行，进程永不出主循环；缺看门狗 | `godot/TODO.md` §8 |
| E03 | 自签证书 / 企业代理 TLS | ☐ | `chat_job.gd` 明确用 `TLSOptions.client()` 校验证书，自签证书“要另想办法” | `godot/scripts/net/chat_job.gd:245` |

---

## 6. 暂缓 / 明确不做（D / N）

| ID | 事项 | 状态 | 说明 | 依据 |
|---|---|---|---|---|
| D01 | **AI 解析需求**（口述 / 粘贴 / 文件 → 需求 JSON） | ⏸ | 2026-09-22 定案暂缓；前置“梁型 → 工位/模板归属”已随多梁型落地而部分具备，但**尚未重启**，代码中无实现 | `godot/TODO.md` §33 |
| D02 | **总量自动分配到各线** | ⏸ | MVP 明确不做，留给后续；当前只有手工 `spec_qty` / 各线 `qty` | `docs/MVP_MULTITYPE.md` §1 |
| N01 | 转盘（90°/180° 换向） | ⛔ | 现场只有横移台车与龙门吊两种换向形式 | `godot/TODO.md` §6 |
| N02 | `completion_event` / `dispatch` 升项目级 | ⛔ | 2026-09-22 定案两个都不升；对比表可加“口径”列（见 R06） | `godot/TODO.md` §32 |
| N03 | 跨方案共用监视器布局 | ⛔ | 监视器布局按方案记住，不跨方案共享 | `godot/PLAN_monitors.md` §9 |
| N04 | 个人工人 / 班次出勤 / 班组人数参与调度 | ⛔ | 班组只建模为全梁场共享的 `crew_<trade>` 容量，不展开到个人 | `docs/MVP_MULTITYPE.md` §11 |
| N05 | 模板库存 | ⛔ | MVP 不做，留给后续 | `docs/MVP_MULTITYPE.md` §1 |

---

## 7. 已落地（不要按旧文档重复排期）

以下能力已在 2026-11-22 之后落地；旧报告 / 旧计划里若仍标“未做”，以本表为准：

- **多梁型 / 多工区 / 多产线**：17 条路线、12 线、3 工区、7231 片端到端、按线 / 区 / 型 KPI、trace v6/v7（新运行 v7）。
- **模板规格绑定**：梁长 / 截面 / 边中精确匹配，找不到兼容模板位 / 同线混规格硬错。
- **人员班组**：布局 `crews` + 左栏折叠段，生成全局 `crew_<trade>`，本步 acquire、不 hold。
- **设备站**：调色板已有 `equipment` 站型（`workbench.gd:62`），可放浇筑 / 张拉 / 压浆设备。
- **台座返回**：`gantry_parking` + `line_buffer` 线上缓冲、按米占停车区、槽位 / 阻挡、张拉压浆工位。
- **工艺配置流程编辑 MVP**：项目级 `craft.json`、规格 → 产线层级树、`CraftFlowCompiler`（标准台座流程）、2a/2b 并行。
- **输入/产出模型（阶段 A/B/C1/C2，2026-12-09）**：`CraftArtifact`（key/label/kind）+ `CraftStep.inputs/outputs/place`；默认继承（串行/分支/join）；自由命名 + 稳定 key 的全局重命名；面板两行式 chip 编辑；`StepDef.produces`（M02）；并行分支 `hand_off`（胎架在骨架吊走前不被下一片梁抢走，班组步末释放）；多产出物 C1/C2（每梁多个 Load、trace v7、回放子骨架、按输入顺序入模 + assemble；第一个骨架可在分支里提前入模、台座/模板位经 `hand_off_bound` 交回主路线）。内模装入/取出与多模板位动态 at 仍见 M07。
- **回放监视器**：浮动卡片、按方案持久化、曲线按列取最大值、等待账本 `wait_cancelled`。
- **共享轨道后端**：`TrackDef.shared` 已实现并有测试（前端产出仍缺，见 M08）。

---

## 8. 事实来源与时效

- 代码核对（2026-12-09）：`StepDef.produces` / `hand_off` 已落地；无 `EngineState` / resume 入口；
  Godot 侧无 `xlsx` 引用；对比表无“口径”列；`equipment` 已在调色板；
  `crews` / `spec_qty` 已进布局与需求模型。
- 文档：`godot/TODO.md`（§36/§37 最新）、`docs/TJ2_STATUS.md`（2026-11-29）、
  `docs/L01_CURE_STARVATION.md`（2026-12-08）、`docs/PLAN_CRAFT_UI.md`、
  `docs/PLAN_PALLET_LINE_BUFFER.md`、`docs/PALLET_RETURN.md`、`docs/MVP_MULTITYPE.md`、
  `godot/PLAN_monitors.md`、`docs/项目现状汇报与后续开发计划.md`（2026-11-22，部分已过期）。
