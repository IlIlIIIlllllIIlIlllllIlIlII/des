# TJ2 多梁型 / 多工区 / 多产线 — 当前状态与断点

> **新对话先读这份**，再读计划文件：
> `C:\Users\Lenovo\.claude\plans\e-workingproject-des-tj2-2026-10-26-1-xl-mossy-llama.md`
>
> 状态日期：2026-11-29。工作分支：`feat/tj2-multitype`（未提交，改动都在工作区）。
> 本文只记"现在到哪了、下一步从哪接"，不重复计划里的设计论证。

---

## 1. 一句话结论

**多梁型 / 多工区 / 多产线的数据模型、配置生成、后端归属校验、真实 Excel 导入、7231 片端到端仿真、按线/区/型 KPI、trace v6 与回放颜色分组，均已打通并各有测试。**

**还没做的**：通用 Excel 映射界面（Batch 7）、严格 25 片/月 ±15% 的节拍标定（Batch 9）、回放的可折叠分组树与监视器分组、文档同步。

---

## 2. 需求对照

| 需求 | 状态 | 说明 |
|---|---|---|
| 多梁型 | ✅ | 17 个生产阶段 → 17 条 `[[routes.*]]`；中文梁型只进 `label` |
| 模板规格（梁长/截面/边中） | ✅ MVP | 布局模板位声明 + 型规格；精确匹配、硬错；见 `docs/MVP_MULTITYPE.md` |
| 换型（同线多阶段/换模停机） | ❌ | MVP 不做；同线模板位规格不一致直接硬错 |
| 多产线 | ✅ | 12 条前进轨；每线独立 `pallet_L01..L10`；`rebar_crew_Lxx`。TJ2 老布局（线未声明规格）仍是每线 `jig_Lxx`；声明规格后胎架按 `(梁长, 截面, 部位)` 全场共享 `jig_<len>_<sec>` |
| 多工区 | ✅ | 3 个工区；`gantry_Z1/2/3` 池；龙门吊轨只投影本区工位 |
| 真实 Excel 导入 | ✅（CLI） | `全布产线` + `Sheet1` + `Sheet3` 确定性解析；未确认不落盘 |
| 端到端 7231 片 | ✅ | 无死锁、全部产完；makespan 33,455h（46.5 月） |
| 按线/区/型报表 | ✅ | `report.json.kpis` + `report.txt` 三张表 |
| trace v6 / 回放分组 | ✅ | 梁带 line/zone/type_label；回放可按梁型/产线/工区着色 |
| 人员班组（全梁场共享） | ✅ | `layout.crews` + 左栏「人员班组」折叠段；生成 `crew_<trade>`，步内 acquire、不 hold；见 `docs/MVP_MULTITYPE.md` §11 |
| 生产线快捷入口 | ✅ | 左栏「生产线」→ 选编号/工区/梁型/梁长/边中 → 画前进方向 → 自动生成前进轨 + 台座/模板/养护棚（紧贴、规格齐）；见 `docs/MVP_MULTITYPE.md` §12 |
| 工艺配置对话框 | ✅ | 顶栏「工艺配置」直接弹 `CraftDialog` 的**规格工艺表**：一行一个梁型（截面/梁长/边中/数量/产线可产性 + 10 道工序单元格）；**「从布局导入」**按前进线的聚合规格生成梁型（同规格去重、不动已有数量、跳过未设规格/混规格线）；产线列绿=唯一匹配（自动写入 `type.line`）、黄=多条、红=无、灰=未设规格；工序用时按梁型覆盖（默认 + `type_process_times`，点单元格编辑三点/波动）；确定后一次落盘；见 `docs/MVP_MULTITYPE.md` §13 |
| Excel 导入界面 | ❌ | 下一轮；当前只有 `python -m beamyard.import_xlsx` |
| 严格 25±15% | ❌ | 软线 20.1–21.2；默认软闸（25% 下限）过，严格闸不绿 |
| 起重吨位匹配 | ❌ | 用户已定后续单独立项 |
| 产线换型硬时间窗 | ❌ | 用 `release_time` 近似（用户已定） |

---

## 3. 已完成到哪

### Batch 0–5（全部完成）

| Batch | 产物 |
|---|---|
| 0 锁表格事实 | `tests/test_excel_fixture.py` |
| 1 Excel 解析器 | `beamyard/import_xlsx.py`、`tests/test_excel_import.py` |
| 2 数据模型 + TOML | `LineDef` / `BeamTypeDef` / `DemandPlan.types`；`tests/test_toml_lines.py`、`tests/test_frontend_field_parity.py` |
| 3 12 线布局 + 池 | `godot/tests/fixtures/tj2_12line.layout.json`、`config/tj2/layout.json`；`test_tj2_layout.gd`、`test_line_pools.gd` |
| 4 17 条路线 | `godot/scripts/claude/config_fallback.gd`、`generator_util.gd`、`toml_writer.gd`；`test_multitype_generation.gd`、`test_multitype_prompt.gd`、`test_line_zone_model.gd` |
| 5 归属校验 | `beamyard/ownership.py`；`tests/test_ownership.py`；空需求文件拒绝回落默认需求 |

### Batch 6（完成）

- `config/tj2/{scenario,process,demand}.toml` 已落库（由 12 线布局 + 17 阶段需求生成）。
- `tests/test_tj2_e2e.py`：
  - 结构闸：12 线 / 3 区 / 17 路线 / 40 台座 / 7231 片；
  - 17 型冒烟：每型 1 片；
  - 全量闸：`TJ2_E2E=1` 才跑（约 100s），按线检查达成率；
  - 默认软闸：不低于 25 片/月 × 75%；严格闸：`TJ2_STRICT_RATE=1` 时按 25±15% 的下限卡。

### Batch 8（基本完成）

- `beamyard/kpi.py`：按线/区/型聚合（计划/产出/首末产成/速率/瓶颈/龙门吊/存梁/平均交付/逾期）。
- `report.json` 增加 `kpis`；`report.txt` 增加「按产线 / 按工区 / 按梁型」。
- `analyze.py` 删除 `bid.split('-')[0]` 梁型推断；梁级明细显示「梁型 / 线-区」。
- trace v6：`beams[]` 带 `line/zone/type_label`；meta 增加 `lines/zones/type_registry/resource_meta`。
- `TraceDoc.MIN_VERSION = 6`；旧 trace 明确要求重导。
- 回放：新增「梁色按：梁型 / 产线 / 工区」下拉；梁行显示梁型与线/区。
- 方案对比：新增「最慢线」列；tooltip 列出各线与各工区达成率。

### 模板规格（梁长 / 截面 / 边中，2026-11-24 追加；MVP 2026-11-27 扩到规格）

- **数据**：型 `length_m` / `section` / `mold`（`demand.json` 的 `types[]`）
  + 布局 form 站点 `params.length_m` / `params.section` / `params.mold`。
- **匹配**：梁长/截面**精确相等**；边/中按能力：
  空模板只接“不区分”，`edge`/`mid` 只接同名，`both`（边中共用）接空/边/中。
- **台车线**：每型只拿兼容的模板位；同线模板位的梁长/截面必须一致。
- **胎架**：只有一种站型 `jigs`；顶板/底板是属性 `params.part`（空/top/bottom），
  和截面一样在属性面板里选。声明规格后按 **(梁长, 截面, 部位)** 全场共享
  `jig_<len>_<sec>` / `top_jig_...` / `bottom_jig_...`，容量 = 全场同规格站数；
  **不要求挂前进线**，自由放也合法；本线规格没有同规格胎架 = 硬错。
  顶/底板可同时画，路线在 `rebar_bind` 同时占用；同一规格与通用胎架混用 = 硬错。
  老布局（线未声明规格）仍按线切 `jig_Lxx`、每线 4 个。
- **移动台座**：也带梁长/截面；必须与本线模板一致（40m 台座不能跑 30m 线），缺/不一致 = 硬错。
  台座池仍按线切，规格只做校验与自动尺寸。
- **外模快拆线**：声明了规格的按**线**生成 `[scenario.resources] form_<line>`
  （不跨线共用）；`form_*` 与内置 `form` 同锁序段。
- **找不到兼容模板位 / 同线混规格 = 硬错**，不许静默退回“用所有模板”。
- 布局站点属性面板已有「可产梁长 / 截面 / 边中能力」；型上的规格来自 Excel
  导入或手改 `demand.json`，**仍无独立界面**。AI 提示词与后端逐工位校验也已接上。
- 完整范围与限制见 `docs/MVP_MULTITYPE.md`。

### 人员班组（全梁场共享，2026-11-28）

- **数据**：布局 `layout.json` 顶层 `crews: {trade: 班组数}`（`rebar/form/pour/tension/grout`）；
  空 = 不建模，生成输出与旧版逐字节一致。
- **生成**：非空时建全局 `crew_<trade>`，**不再建每线 `rebar_crew_<line>`**；
  工序本步 acquire 班组、步末自动释放，**不 hold**；设备在班组之前。
- **界面**：左栏资源面板的「人员班组」折叠段（就地五个 SpinBox + 摘要，不弹窗）；
  资源模板段也可折叠，收起时头上仍显示「共 N 组」。随布局自动保存。
- **报表/trace**：`crew_*` 自动进资源表与全局瓶颈；`resource_meta` 标为
  `{line:"", zone:"", kind:"crew"}`（全局资源，不归属任何线/区）。
- **不做**：工区/产线归属、个人工人、班次出勤、每班组人数参与调度。
- 完整口径见 `docs/MVP_MULTITYPE.md` §11。

### 生产线快捷入口（2026-11-29）

- 左栏「生产线」拖到画布 → 规格对话框（编号自动 Lxx 可改、工区默认 Z1、
  梁型/梁长/边中）→ 上膛画前进方向 → 松手生成一条 `forward` 轨 + 三站
  （移动台座 → 模板 → 养护棚），按画布最小框紧贴，线长按资源自动。
- 规格写到各站支持的字段；**不建**返回线/横移轨/胎架/存梁/装车/龙门吊 —— 用户后面补。
- 设了梁长/截面后，生成前仍需**全场有同规格胎架**（按规格共享，放哪条线都行；
  没有则硬错，对话框已写明）。
- **所有台车轨**选中后都可改 截面/梁长/边中（写透到本轨所有站，混规格会提示）；
  前进轨另有 编号/工区，普通折返线可用「设为生产线」升格（自动分配 Lxx、补工区/线型）；
  拖到台车轨上的资源自动继承规格；徽标显示 `Lxx · 截面 梁长 · 边中`（普通轨只显示规格）。
- 单线约束：**移动台座不限台数，模板仍限 1 个**；用「铺轨 → 台车前进线」画的轨道
  会自动带出下一个 `Lxx`（不只生产线向导）。
- 牙：`godot/tests/test_line_wizard.gd`；详见 `docs/MVP_MULTITYPE.md` §12。

---

## 4. 真实数字（当前最全一次）

运行：`results/tj2/final/report.json`、`results/tj2/final/report.txt`

- 需求：**7231 片**（产线表）；未分配 **652** 片（10m 板 496 + 10m T 156）；排产对齐 **7883**；未修正账 **8110**。
- 规模：12 线 / 3 区 / 17 阶段 / 40 台座（L01–L10）/ 6 台龙门吊（2/区）。
- makespan：**33,455.13 h ≈ 46.5 个月**。
- 分线达成率（片/月）：

| 线 | 速率 | 线 | 速率 |
|---|---|---|---|
| L01 | 20.1 | L07 | 20.5 |
| L02–L06 | 20.2–20.3 | L08 | 21.2 |
| L09 / L10 | 21.8 | L11 / L12 | 43.7 / 32.2 |

- 严格下限 21.25：L01–L08 未达，L09/L10 刚过；L11/L12 高于目标（提前干完，不算错）。
- 默认软闸下限 18.75：全部通过。
- 瓶颈：软线每线 **4 台座 + 4 胎架**，台座周转约 **143h**；L09 胎架均等约 **10,503h**（排队在等台座池）。
- 按区：Z1 81.0 / Z2 67.1 / Z3 63.6 片/月（跨线合计）。

> **注意**：计划文件里写"总计约 29 个月"来自「全部产线」第 19 行总时长，那一行对换型线不可靠。
> 按阶段累加，最长线是 L09：20.56 + 20 = **40.56 个月**。46.5 个月比它多约 14.6%。

---

## 5. 标定过程中修掉的真问题

1. **watchdog 上界只取单片最坏值**（`beamyard/model.py`）
   489 片梁在第 ~5755h 被误判死锁。改为按梁数求和；牙在 `tests/test_guard.py`。
2. **全局胎架池**被一条线占满（等台座时一直占着胎架），12 线总产能塌到 ~28 片/月。
   当时改为每线 `jig_<line>`（4 个）——那是**容量配额**，不是物理归属。
   现在声明规格的线改为**按规格全场共享** `jig_<len>_<sec>`；争用按 FCFS，
   配额问题交给 `beamyard/policy.py`，不再切资源名。老布局保留每线 4 个。
3. **全局钢筋班组**跨线抢用。改为每线 `rebar_crew_<line>`（1 个）。
4. **外模线先抢扁平 `bed` 槽**，饿死 10 条台车线（总 makespan 18.7 万小时）。
   在上台座前加 `wait_free = "form"` 闸门。
5. **标定容量**：L01–L10 每线补第二个模板位（`f0Xb`，offset 104m）；
   全部 12 线补第四养护位（`c0Xd`，offset 176m）。布局 187 个站。

---

## 6. 未完成 / 欠账

| 项 | 说明 |
|---|---|
| **Batch 7 Excel 界面** | 通用 `xlsx → grid` + 粘贴/Excel 入口 + 长表/矩阵/产线排产三种映射 + 保存 profile；TJ2 作为第一个内置方案。AI 只建议映射，不产出数字。 |
| **Batch 9 标定** | 要严格 25±15%，需要真实节拍（浇筑/初凝/拆模/张拉/压浆/养护）、台座/胎架/模板/养护位数量；或把 25 片/月当设计目标、保留软闸。 |
| 存梁滞留 / 架梁节奏 | 当前 `install_h` 不设，梁移入存梁即放行；30% 存梁数未用于容量。 |
| 起重吨位 | 10T/60T/80T/100T 与单梁重匹配，用户已定后续。 |
| 回放分组打磨 | 可折叠「区 → 线 → 梁」树、监视器按 `resource_meta` 分组。当前是颜色分组 + 行内标注。 |
| 模板规格 UI | 布局 form 站点已有「梁长 / 截面 / 边中」；**型上的规格仍无独立界面**（Excel 导入或改 `<项目>/demand.json` 的 `types[]`）。AI 提示词已带允许模板位，后端逐工位校验会拦越界。 |
| 换型 | 同线多阶段、换模停机、阶段间依赖都未建模；MVP 直接拒绝同线混规格。 |
| 文档同步 | 计划文件 Batch 3 还写「每线 1 模板 / 3 养护位」；实际已标定为 2 / 4。计划里的"29 个月"也应改为 L09 的 40.56 个月。 |
| 真实 TJ2 trace v6 | 未导出（体量大）；trace v6 已在 `raceway_demo` 和小夹具上验证。 |

---

## 7. 复现命令

### 测试

```bash
# Python（默认 286 通过，1 跳过 = 全量 e2e）
python -m pytest -q

# TJ2 全量 e2e（约 100s，软闸）
TJ2_E2E=1 python -m pytest tests/test_tj2_e2e.py -q -s

# 严格 25±15% 闸门（当前会失败，用于标定验收）
TJ2_STRICT_RATE=1 TJ2_E2E=1 python -m pytest tests/test_tj2_e2e.py -q -s
```

```bash
# Godot（不在 PATH，用桌面 console exe；新增 class_name 后先 --import）
GODOT="C:/Users/Lenovo/Desktop/Godot_v4.7-stable_win64_console.exe"
"$GODOT" --headless --path godot --import
for f in godot/tests/test_*.gd; do
  s="${f#godot/}"
  "$GODOT" --headless --path godot --script "res://$s" && echo "OK $s"
done
```

### 重新生成 TJ2 三份 TOML

```bash
"$GODOT" --headless --path godot --script res://tests/gen_multitype.gd -- \
  "E:/WorkingProject/des/godot/tests/fixtures/tj2_12line.layout.json" \
  "E:/WorkingProject/des/godot/tests/fixtures/tj2_demand.json" \
  "E:/WorkingProject/des/results/tj2/stage"
# 然后手动拷到 config/tj2/（或直接输出到 config/tj2/）
```

### 导入 Excel

```bash
# 预览（不写盘）
python -m beamyard.import_xlsx \
  --xlsx "汕汾改扩建TJ2标预制梁统计2026.10.26(1).xlsx" \
  --out-preview results/tj2/preview.json

# 确认写入项目计划
python -m beamyard.import_xlsx --xlsx ... --confirm \
  --demand-json <项目>/demand.json
```

### 跑真实梁场

```bash
python -m beamyard.main run \
  --scenario config/tj2/scenario.toml \
  --process config/tj2/process.toml \
  --demand-file config/tj2/demand.toml \
  -r 1 --seed 42 --no-detail \
  --out results/tj2/final \
  --export-json results/tj2/final/report.json
```

---

## 8. 关键文件地图

**后端**
- `beamyard/import_xlsx.py` — 专用 Excel 解析器（预览/确认）。
- `beamyard/ownership.py` — 多线归属硬校验；`SimulationEngine._validate()` 调用。
- `beamyard/kpi.py` — 按线/区/型 KPI。
- `beamyard/config.py` — `LineDef` / `BeamTypeDef` / `RunConfig.lines/beam_types`；空需求文件闸门。
- `beamyard/model.py` — `_guard_h` 修正。
- `beamyard/trace.py` — trace v6 元数据。
- `beamyard/analyze.py` — 报表三张 KPI 表 + 梁级明细去掉前缀推断。

**前端**
- `godot/scripts/claude/config_fallback.gd` — 17 条路线、每线池/班次、`_build_fixed_bed_route`、`line_contexts`。
- `godot/scripts/util/generator_util.gd` — 每线/区池、工区过滤、`zone_errors`、`gantry_span_warnings`。
- `godot/scripts/io/toml_writer.gd` — `[lines.*]` / `[[beam_types]]`、归属校验。
- `godot/scripts/claude/{prompt_builder,section_gate}.gd` — 提示词归属段、AI 禁写归属节。
- `godot/scripts/data/{line_def,beam_type_def,demand_plan,demand_row,station_def}.gd`。
- `godot/scripts/trace/trace_doc.gd` — MIN_VERSION 6 + 四张归属表。
- `godot/scenes/workbench/replay_panel.gd` + `ReplayPanel.tscn` — 梁色分组。
- `godot/scenes/workbench/run_compare_dialog.gd` + `RunCompareDialog.tscn` — 最慢线/区 tooltip。
- `godot/scripts/data/yard_layout.gd` — `crews` 字段与 `to_dict/from_dict` 往返。
- `godot/scenes/workbench/{Workbench.tscn,workbench.gd}` — 左栏两个折叠段（资源模板 / 人员班组）+「生产线」快捷入口。
- `godot/scenes/workbench/{line_dialog.gd,LineDialog.tscn}` — 生产线规格对话框。

**配置 / 夹具**
- `config/tj2/{layout,scenario,process,demand}.toml`。
- `godot/tests/fixtures/tj2_12line.layout.json`、`tj2_demand.json`。
- `results/tj2/final/{report.json,report.txt}`（最新结果）。

---

## 9. 设计红线（不要踩回去）

1. **调度语义不改**：引擎只加了归属校验、watchdog 修正、trace 元数据；资源请求/锁序/绑定
   一行没动。排队策略走 `beamyard/policy.py` 的 FCFS/EDD 接口，默认行为与旧版一致。
2. **多线模式禁止全局 `pallet` / `jig` / `rebar_crew` / `gantry1`**：按线/区切；池成员互斥。
   唯一例外：用户显式配置的共享班组 `crew_<trade>`（全梁场有意共享，本步 acquire、不 hold）；
   以及**声明规格后的胎架**按规格共享 `jig_<len>_<sec>`（不是全局 `jig`，只让同规格的线竞争）。
   老布局（未声明规格）仍按线建 `rebar_crew_<line>` / `jig_<line>`。
3. **外模线先 `wait_free = "form"` 再 `mount_bed`**：否则扁平 `bed` 会被抢光，饿死台车线。
4. **`_guard_h` 必须随梁数增长**：不能退回 `max`。
5. **trace v6 闸门**：旧 trace 不许静默按新分组显示。
6. **确定性数字不交给 AI**：Excel 的数量/合计由程序算；AI 最多建议映射。
7. **不从 `beam_id` 前缀推断梁型**：一律读 `cfg.beam_types`。
8. **布局夹具的 `version` 必须是 1|2**：`LayoutIO` 不认 3（尽管有 rails）。
9. **模板规格只认显式字段**：站点 `params.length_m/section/mold`、型 `length_m/section/mold`；
   不从 id、label 或 `template` 文本反推（Excel 的标签映射是显式表）。
   找不到兼容模板位、或同线模板位梁长/截面不一致时**必须硬错**，不许退回"用所有模板"。
10. **MVP 一条线只一种梁长/截面**：不做换型；同线混规格 = 硬错。

---

## 10. 新对话建议的第一件事

1. 读本文 + 计划文件。
2. 跑 `python -m pytest -q` 和 Godot 循环，确认 316/1skip、全绿。
3. 让用户二选一：
   - **Batch 9 标定**：向用户要真实节拍/台座/胎架/模板/养护位/存梁与架梁节奏；目标把软线从 20.1 拉到 21.25+。
   - **Batch 7 通用导入**：先做 `xlsx_to_grid` + 映射对话框 + profile；TJ2 变内置方案；AI 只建议映射。
4. 若继续标定，优先看 `results/tj2/final/report.txt` 的「按产线」与资源表里的 `jig_Lxx` / `pallet_Lxx` 等待。
5. 若做通用导入，先定三种形态（长表 / 矩阵 / 产线排产）的 profile schema，再动 UI。

---

## 11. 移动台座返回：简化模型（第一版已实现，跨线共享/阻挡未做）

按 `docs/PALLET_RETURN.md` 收敛，2026-11-29 落地：

- ✅ 布局开关 `pallet_return_mode = "gantry_parking"`；空 = 旧模型（老布局零变化）；
- ✅ 停车区**动态按米占**：`resources.parking_<zone>` 存返回线总长；
  每台车按自己的 `length_m` 占位（混规格不会算错）；没有返回线/长度为 0 硬错；
- ✅ 空台座不再沿轨回程：`pallet_to_form` 带 `empty_by_gantry`，由龙门吊 0h 搬；
  不占轨道段、不计走行、不建模与吊梁抢龙门吊；头端 `xfer_head` 在新模式下不生成；
- ✅ 后端每台台座一个常驻代理：卸梁后回停车区，满了在 `returning` 等位；
- ✅ 台座载梁在轨移动仍按距离/速度计时；
- ✅ **台座按同工区 + 同规格共享** `pallet_<zone>_<len>_<sec>`；跨线派工时由
  龙门吊 0h 搬到目标线，运行时改 `_mover_track`（配置 home track 不改）；
- ✀ **单轨 first-reachable 阻挡未做**：方案见 `docs/PLAN_PALLET_RETURN.md` §6.1
  （第一个可达空位、等挡路站）；当前每线一模板/一养护棚，候选组退化为单点；
- ✀ 返回线拓扑、横移连接、空台座沿轨空驶、返回段阻挡第一版不做。

测试：`godot/tests/test_pallet_return.gd`、`tests/test_pallet_return.py`。
UI：左栏「台座返回」折叠段 + **工艺配置对话框顶部的台座返回开关**（同一份布局字段）。
实施切片与遗留见 `docs/PLAN_PALLET_RETURN.md` §6。

**单轨 first-reachable 阻挡**：方案已记录在 `docs/PLAN_PALLET_RETURN.md` §6.1，未实现。
**TJ2 重新标定**：用户 2026-11-29 明确暂不管。

## 12. 工艺配置可视化流程编辑

方案见 `docs/PLAN_CRAFT_UI.md`。2026-11-29 **切片 A + B MVP 已落地**：

- 项目级 `craft.json`（`CraftPlan` / `CraftFlow` / `CraftStep`），随项目打开/保存；
- 工艺配置里新增流程区：规格 → 产线，工序默认折叠，可同时展开多条；
- 一行一道工序，设备/人力写完整占用集合；2a/2b 并行；创建标准流程、复制为新流程、校验；
- `CraftFlowCompiler` 标准台车流程 → `RouteStep`，与 `_build_pallet_route` 等价性测试通过；
- 生成器按 assignment 选流程；没有 `craft.json` 的工程输出不变；craft 变更会作废试运行。

已合成一张层级树：规格组 → 产线 → 工序（工序默认折叠，可同时展开多条）。
规格组改规格与**规格数量**（`DemandPlan.spec_qty`，权威）；产线数量是只读“分配”，
多线规格数量不足时提示“待分配 N 片”，不自动重分。
旧的 10 个“工序用时格子”已从 UI 移除，流程行里的三点时长取代。
欠账：自动搬运/等待的灰色只读行未在 UI 显示；跨线复制的“目标产线”弹层未做；
固定台座/外模快拆线的编译器未做。
