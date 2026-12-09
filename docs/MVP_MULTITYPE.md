# MVP：多梁型 + 模板规格绑定

> 状态日期：2026-11-29。分支：`feat/tj2-multitype`（未提交，改动在工作区）。
>
> **一句话**：一条线同一时刻只产一种规格；全厂多种规格并行生产；模板位决定
> “这一套能产什么梁”；梁型只能绑到规格完全匹配的模板位。**不建模换型。**

---

## 1. 范围

### 做

- 梁型带规格：梁长 + 截面 + 边/中要求；
- 模板位带规格：可产梁长 + 截面 + 边/中能力（含“边中共用”）；
- 生成时按规格**精确绑定**：找不到兼容模板位 → 硬错，不退回“用全部模板”；
- 后端归属校验同步拦规格越界（手改/AI 链也拦得住）；
- 布局属性面板可设置模板位的三项规格；
- Excel 导入按梁型标签/模板列写入规格。

### 不做（留给后续）

- **换型**：同一线多阶段、换模停机时间、阶段间依赖；
- 总量自动分配到各线；
- 目标产能判语、资源扫描界面、起重吨位、模板库存。

---

## 2. 数据模型

| 位置 | 字段 | 取值 |
|---|---|---|
| 梁型 `BeamTypeDef` | `length_m` | 数值（如 40.0）；0 = 未指定 |
| | `section` | `box` / `t` / `double_t`；空 = 未指定 |
| | `mold` | `edge` / `mid`；空 = 不区分 |
| 模板位 `StationDef.params` | `length_m` | 数值；0 = 未设置 |
| | `section` | `box` / `t` / `double_t`；空 = 未设置 |
| | `mold` | `edge` / `mid` / `both`；空 = 不区分 |
| 胎架 `StationDef.type` | `jigs` | 胎架只有一种站型 |
| 胎架 `StationDef.params` | `part` | 空 = 通用 / `top` 顶板 / `bottom` 底板 |
| | `length_m` | 数值；0 = 未设置 |
| | `section` | `box` / `t` / `double_t`；空 = 未设置 |
| 移动台座 `StationDef.params` | `length_m` | 数值；0 = 未设置 |
| | `section` | `box` / `t` / `double_t`；空 = 未设置 |
| 产线 `LineDef` | `length_m` / `section` | 由本线模板位推导；全线必须一致 |
| | `molds` | 本线能接受的梁型 mold 值（`""` / `edge` / `mid`） |
| | `form_specs` | `{工位 id: {length_m, section, mold}}`，供后端逐工位校验 |

字段前后端一一对应，`tests/test_frontend_field_parity.py` 有牙。

---

## 3. 匹配规则

### 梁长 / 截面

**精确相等**。40m 型不能用 30m 模板，箱梁不能用 T 梁模板；没有“向下兼容”。

### 边 / 中

模板位能力 → 它能接受的梁型 mold：

| 模板位 `mold` | 能接受的梁型 |
|---|---|
| 空（不区分） | 空 |
| `mid`（中梁专用） | `mid` |
| `edge`（边梁专用） | `edge` |
| `both`（边中共用） | 空 / `edge` / `mid` |

“中边共用1套”在 Excel 里写成梁型 `mold = ""`，布局把模板位设成 `both`；
同一套模板**可同时**接边梁型和中梁型，容量由这套模板自己排队。

### 一条线

- 本线所有模板位的梁长/截面必须一致（MVP 不换型，不一致 = 硬错）；
- 边/中能力可以不同（一条线可以既有中梁位、又有共用位）；
- 产线级 `molds` 是各模板位能力的并集。

### 胎架

胎架只有一种站型 `jigs`，顶/底板是属性 `params.part`。

**声明了规格的线（新模型）：按规格全场共享**

| `part` | 生成的资源 | 说明 |
|---|---|---|
| 空 | `jig_<梁长>_<截面>`，如 `jig_25_box` | 通用胎架 |
| `top` | `top_jig_<梁长>_<截面>` | 顶板胎架 |
| `bottom` | `bottom_jig_<梁长>_<截面>` | 底板胎架 |

- 胎架的能力是 **(梁长, 截面, 部位)**，**不是某条线**：同规格的所有线 acquire
  同一个池；容量 = **全场同规格胎架站数**；
- 胎架**可以自由放置 / 挂在钢筋区轨上**，不再要求挂在前进线上；
- 校验：声明了规格的线，全场至少要有一个同规格胎架，否则硬错；
- 同一规格只能选一种模式：通用，或顶板/底板；两种混画 = 硬错；
- 老布局（线没声明规格）：保持按线切 `jig_<line>`、每线 4 个的旧标定，
  零迁移。

**占用语义（MVP 简化）**：一片梁在 `rebar_bind` 占用该规格的全部胎架池
（只有顶板 → 占顶板；顶+底都画 → 两者都占），一直 hold 到台座来取骨架，
`release_jigs` 一起释放。没有单独建模“顶板/底板两路并行绑扎”，那需要后端
fork 支持跨步持有（见 `godot/TODO.md`）。

**排队策略**：同规格多条线争一个胎架池时，默认按 **FCFS**（先到先得）排队；
策略层在 `beamyard/policy.py`，以后可以按资源池加优先级/轮转/按线预留，
**不再把配额写进资源名**。详见 §14。

### 移动台座

- 移动台座也按**梁长 / 截面**区分：40m 台座只能跑 40m 线，30m 台座不能跑 40m 线；
- 本线模板声明了梁长/截面后，**每台移动台座也必须声明相同规格**；缺/不一致 = 硬错；
- 台座池仍按线切（`pallet_<line>`），规格只做校验与自动尺寸，不改变调度语义。

---

## 4. 三层闸门

| 层 | 做什么 | 位置 |
|---|---|---|
| 生成 | 按规格过滤模板位；找不到/混规格 → 硬错 | `ConfigFallback._forms_for_type`、`_mold_errors` |
| 前端自检 | 写 TOML 前把上面那些硬错并入 errors，拒绝落盘 | `ConfigFallback.build` |
| 后端归属 | 逐型校验线级规格 + 逐工位校验 `form_specs`；越界拒跑 | `beamyard/ownership.py` |

AI 链也不能绕过：`[lines.*.form_specs.*]` 由程序补进 `process.toml`，后端按它检查
AI 写的 `move.to/from` 是否落在兼容模板位上；提示词同时列出允许模板位。

---

## 5. 布局怎么设置

选中一个 `form` 站，右侧属性面板：

- **按规格自动尺寸**（默认开）；
- **可产梁长（米，0 = 未设置）**；
- **截面**：未设置 / 小箱梁 / 单T梁 / 双T梁；
- **边/中能力**：不区分 / 中梁专用 / 边梁专用 / 边中共用。

选中一个 `jigs`（胎架）站：

- **按规格自动尺寸**（默认开）；
- **部位**：通用 / 顶板 / 底板；
- **可绑扎梁长（米，0 = 未设置）**；
- **截面**：未设置 / 小箱梁 / 单T梁 / 双T梁。

选中一个 `pallet`（移动台座）站：

- **按规格自动尺寸**（默认开）；
- **可承载梁长（米，0 = 未设置）**；
- **截面**：未设置 / 小箱梁 / 单T梁 / 双T梁；
- **速度（米/秒）**仍保留。

**自动尺寸规则**：

- 梁长沿轨道方向（轨道横向 → `plan_w_m`；纵向 → `plan_d_m`；自由站默认 `plan_w_m`）；
- 模板/养护棚/张拉压浆工位横向固定按 **8m**（画的是工位占地，不跟梁的截面宽走）；
- 移动台座/胎架横向仍按截面宽默认表：小箱梁 2.5m（250cm）/ 单T梁 0.8m（80cm）/ 双T梁 2.0m（200cm）；
- 手动改平面尺寸 → 自动关闭（以手填为准）；勾回「按规格自动尺寸」立即重新套用；
- 自动尺寸若与相邻资源重叠，保留原尺寸并提示，不硬挤。

只认这里的显式设置，不从模板 id、label 或 Excel 文字反推。

**挂轨吸附**：资源吸到轨道后，沿轨拖动会吸附当前网格（横轨吸 x、纵轨吸 y）；
站心离轨端至少半个站长（按画出来的框），避免一半在轨外。老布局里已经越界的站，
在拖动或改尺寸时会被夹回轨内。

---

## 6. Excel 导入

`python -m beamyard.import_xlsx` 会：

- 梁长/截面：按阶段标签的显式映射（`40米箱梁 → 40.0/box`、`30米T梁 → 30.0/t`…）；
- 边/中：`中梁1套 → mid`、`边梁1套 → edge`、`中边共用1套 / 1套 → 空`。

导入只写 `demand.json` 的类型规格；**模板位规格在布局里设**，两边不一致会硬错。

---

## 7. 已知限制（MVP 的边界）

1. **一条线只能一种梁长/截面**。TJ2 现有 L08/L09/L10/L12 的同线多阶段在 MVP 里
   表达不了；TJ2 全量等换型阶段。
2. **外模快拆线**：声明了规格的线用按线的扁平资源 `form_<line>`；
   若一条线有多个不同边/中能力的模板位，MVP 会把它们合成一个容量池。
   实际同线共用一套模板时没有差别；分开的边/中位要等后续细化。
3. **型上的规格没有独立界面**：来自 Excel 导入或手改 `<项目>/demand.json` 的
   `types[]`。布局是模板规格的权威。
4. **胎架只区分梁长/截面/部位，不区分边/中**；声明规格后按规格全场共享一个池
   （容量 = 同规格站数），不区分单个胎架身份。顶/底板是两路并行绑扎 + 各自延续
   持有的明细留给后续（需要后端 fork 支持跨步持有）。
5. 换型时间/阶段依赖不在模型里；同线多阶段只能用 `release_time` 近似（且本次 MVP
   会因“同线规格不一致”直接拒绝）。

---

## 8. 资源配色（开发用，不是用户设置）

全局配色表：`godot/resources/resource_colors.json`。**改完重启 Godot 生效。**

- 键：`form` / `jigs` / `jigs_top` / `jigs_bottom` / `rebar` / `cure` / `curing` /
  `storage` / `truck` / `mover` / `pallet` / `bed` / `equipment`；
- 画布站点颜色与左侧资源面板按钮颜色**共用这一张表**；
- 文件缺失/JSON 坏掉时回退到代码里的默认表（`ResourceColors.DEFAULTS`）；
- 这是开发者调色用的，不写进项目、没有用户界面入口。

---

## 9. 验证

```bash
# Python（默认 303 通过，1 跳过 = 全量 e2e）
python -m pytest -q

# 规格路由 / 硬错
python -m pytest tests/test_beam_spec.py -q
python -m pytest tests/test_excel_import.py -q
```

```bash
GODOT="C:/Users/Lenovo/Desktop/Godot_v4.7-stable_win64_console.exe"
"$GODOT" --headless --path godot --import
"$GODOT" --headless --path godot --script res://tests/test_beam_spec.gd
"$GODOT" --headless --path godot --script res://tests/test_form_spec_ui.gd
"$GODOT" --headless --path godot --script res://tests/test_mold_routing.gd
"$GODOT" --headless --path godot --script res://tests/test_multitype_prompt.gd
```

端到端冒烟（规格布局 + 三型）：

```bash
# 1) 生成
"$GODOT" --headless --path godot --script res://tests/gen_multitype.gd -- \
  <layout.json> <demand.json> <cfg_dir>
# 2) 跑仿真
python -m beamyard.main run \
  --scenario <cfg_dir>/scenario.toml --process <cfg_dir>/process.toml \
  --demand-file <cfg_dir>/demand.toml -r 1 --seed 42 --no-detail \
  --out <out_dir> --export-json <out_dir>/report.json
```

---

## 10. 关键文件

- 数据：`godot/scripts/data/{beam_type_def,line_def,station_def}.gd`、`beamyard/config.py`
- 生成：`godot/scripts/claude/config_fallback.gd`（`_forms_for_type`、`_mold_errors`、`_line_def_from_ctx`）
- 写盘：`godot/scripts/io/toml_writer.gd`、`beamyard/config.py` 的 `_build_*_lines`
- 校验：`beamyard/ownership.py`（`_form_spec_matches`）
- 界面：`godot/scenes/workbench/workbench.gd`（form 站属性面板）
- 导入：`beamyard/import_xlsx.py`（`_SPEC_BY_LABEL`、`_TYPE_MOLD_BY_TEMPLATE`）
- 提示词：`godot/scripts/claude/prompt_builder.gd`
- 测试：`godot/tests/test_beam_spec.gd`、`test_form_spec_ui.gd`、`tests/test_beam_spec.py`

---

## 11. 人员：全梁场共享班组

**口径**：不考虑工区；整个梁场共享一份班组池；不建模个人 / 班次 / 出勤。

| 工种键 | 显示 | 占用的工序 |
|---|---|---|
| `rebar` | 钢筋班组 | `rebar_bind` |
| `form` | 模板班组 | `formwork`、`strip` |
| `pour` | 混凝土班组 | `pour` |
| `tension` | 张拉班组 | `tension` |
| `grout` | 压浆班组 | `grout` |

- 数据在方案布局里：`layout.json` 顶层 `crews: {trade: 班组数}`；
  **左栏资源面板里的「人员班组」折叠段**就地编辑（不弹窗），改完立刻落盘。
- **0 / 缺 = 该工种不建模**（工序不占班组）；整个 `crews` 为空 = 不建模人员，
  生成结果与旧版**逐字节一致**。
- 生成 `crew_<trade>` 全局资源；配置了班组时**不再生成每线 `rebar_crew_<line>`**。
- 班组**本步 acquire、步末自动释放，绝不 hold**（避免跨步持有打破锁序）。
  同一 acquire 列表里设备在前、班组在后。
- 报表：`crew_*` 进入资源利用率表与全局瓶颈 Top3，中文名来自 `resource_labels`；
  trace v6 的 `resource_meta` 把它标为全局资源（`line=""`、`zone=""`、`kind="crew"`）。
- 已知限制：按线 KPI 的瓶颈只看本线资源（全局班组不重复计入每条线）；
  Excel 导入不写班组。

**验证**：`test_layout_crews.gd`、`test_crew_resources.gd`、`test_crew_routes.gd`
（含后端真跑锁序）、`test_crew_panel.gd`（左栏就地编辑 + 折叠）、`test_dialogs.gd`、
`test_line_wizard.gd`（生产线快捷入口）、
`tests/test_trace_v6.py::test_trace_resource_meta_marks_crew_global`。

---

## 12. 生产线快捷入口

左栏「资源模板」顶部有「生产线」：拖到画布（或双击）先选：

- 产线编号（自动取下一个 `Lxx`，可改，必须唯一）；
- 工区（默认 `Z1`）；
- 梁型/截面、梁长、边/中（都可不设；选了梁型就必须填梁长，
  否则会得到一条生成不了的线）。

点「下一步：画线」后在画布拖动画出**前进方向**，松手自动生成：

- 一条 `kind=pallet, role=forward` 的前进轨（写 `line_id` / `zone` / `line_kind=flexible_ring`）；
- 三个默认站：**移动台座 → 模板 → 养护棚**，按画布最小框（96×68 保底）依次紧贴；
- 线长 = 三个框沿轨长度之和（画线只提供起点和方向，长度不算）；
- 规格写到各站支持的字段：模板 `length_m/section/mold`、台座 `length_m/section`、
  养护棚 `length_m`。

**不生成**返回线、横移轨、胎架、存梁、装车、龙门吊 —— 用户后面自己拖/铺。
无返回轨时 `GeneratorUtil._build_raceway()` 的闭环边沿同一轨折返，不会硬错。

限制：

- 方向按主轴对齐（斜线会归到横/竖）—— 资源框是轴对齐矩形，斜排会互相压住；
- 设了梁长/截面后，硬规则要求**全场有同规格胎架**（胎架按规格共享，放哪都行），
  否则生成报“全场没有同规格的胎架”；对话框里已提前写明；
- 与已有资源重叠时这次不落，保留规格与画线状态，让用户换个位置重画。

### 轨道 = 生产线（聚合编辑）

**所有台车轨**（`kind=pallet`，普通折返线和前进线都算）选中后，右侧都会出现
「本轨资源/产线」段：梁型（截面）/ 梁长 / 边中 + 本线资源摘要。
前进线再多一层**产线身份**（产线编号 / 工区）；带 `line_id` 的前进轨标题是「产线（本轨）」，
没编号的是「产线（本轨 · 待编号）」，普通折返线标题是「本轨资源（台车线）」。

- 普通折返线还不是产线：面板上有「设为生产线」按钮 —— 改成前进线、分配下一个
  唯一编号 `Lxx`、补齐 `line_kind` 与工区（空则 `Z1`）。**不会**因此重排已有资源。
- 返回轨 / 横移轨 / 龙门吊轨不显示梁规格（它们不是生产线）。
- **一条线上移动台座不限台数**（台座池按线切，多台是正常布置）；
  **模板仍限 1 个**，超过会在保存时提示（本版一条线只放 1 个模板位）。
- **自动编号**：除了「生产线」向导，用「铺轨 → 台车前进线」画出的轨道也会
  自动带出下一个 `Lxx`（`line_kind=flexible_ring`）；普通台车线、返回轨、横移轨、
  龙门吊轨不写 `line_id`。
- **重叠可读**：移动台座画在固定资源**上面**，用 ~35% 半透明填充 + 高对比轮廓
  （选中提到 70% 并不透明）；站名标签**不加底色**，位置是固定锚点
  （固定资源 = 框内居中；移动台座/龙门吊 = 框正上方），**不随视野/别的标签挪位**。
- 字叠字时按 **选中 > 固定资源 > 移动台座/龙门吊** 的优先级，低的直接隐藏；
  资源没有**完整**落在画面里（一半移出镜头）时不画它的标签。
  标签本身仍在屏幕空间（字号不随缩放变），但位置由站点坐标算，所以平移画布时
  跟资源一起走，不会相对资源跳动。

- **写透、不另存**：改一项会同步到本轨所有支持该字段的站 —— 模板 `length/section/mold`、
  台座 `length/section`、胎架 `length/section`、养护棚只 `length`。
  规格仍在各站 `params` 上；老布局零迁移，`line_contexts()` 一行不用改。
- **混规格**：站与站不一致时对应字段按“未设置”显示，并提示“本线资源规格不一致；
  改一项就会统一”。生成器本来就会硬错，这里给的是修复入口。
- **自动继承**：拖到这台车轨上的模板/台座/胎架/养护棚会自动带上本轨规格
  （“缺什么再拖”不会拖出一个异类）—— 普通折返线同样适用。
- **轨道徽标**：前进轨 + 编号显示 `L01 · 小箱梁 24m · 边中共用`；普通台车轨
  只在设了规格时显示规格本身，未设规格仍显示「台车线」。
- **重排**：向导生成的线带 `auto_layout=true`，改梁长时自动紧贴重排（起点/方向不动）；
  手排的线没有这个标记，只同步属性，可点「按当前规格紧贴重排本线」手动重排。
- 规格聚合的适用面是**所有台车轨**；但只有「前进线 + `line_id`」才进
  `line_contexts()` 多梁型生成（与生成器同一口径）—— 普通台车轨要先点「设为生产线」。
- 改「产线编号/工区」只改布局这一层；项目需求计划里 `types[].line` / `zone`
  仍指向旧值，生成前要一起改过来（计划属于项目，不属于某份布局）。

---

## 13. 工艺配置：一张规格工艺表

顶栏「工艺配置」不再切右侧 AI 侧栏，**直接弹 `CraftDialog`**；对话框是一张
**规格工艺表**：一行 = 一个梁型，需求字段和它的工序用时在同一行。确定后一次性写盘，取消不改。
默认窗口 1160×760；行多时表内滚动。

### 表结构

| 列 | 内容 |
|---|---|
| 截面 / 梁长 / 边中 / 数量 | 需求（旧数据缺规格显示「未设置 / 0」） |
| 产线 | 只读**可产性**：绿=唯一匹配（自动写入 `type.line`）、黄=多条匹配（不自动挑）、红=无匹配、灰=梁型未设规格（已有绑定显示 `Lxx ?`）；tooltip 列全部候选 |
| 10 道工序 | 单元格显示该梁型的**常规**用时；`*` = 有最快/最慢波动；灰=继承默认，亮=本型覆盖 |
| ✕ | 删除该规格（连同需求行和它的工艺覆盖） |

- 第一行是**默认（所有规格）**，编辑它就是所有梁型继承的默认工艺。
- 「显示三点」开关：关=每格只显示常规；开=每格显示 `最快/常规/最慢`。
- 点任意工序单元格 → 下方出现编辑条：最快 / 常规 / 最慢 +「按三点波动」+「恢复默认」；
  只改当前行（默认或某个梁型）× 当前工序。
- 关闭波动时最快/最慢变灰并等于常规，保存等值三元组 `[m,m,m]`。
- 某型多条/逐片需求行时，数量只读（保存时汇总回类型）。
- **产线可产性**：匹配口径 = `ConfigFallback.line_context_accepts_type()`，与 `build()` 的
  硬错检查同一套（线不混规格、梁长/截面精确相等、有兼容 `mold` 的模板位、承梁工位兼容）。
  唯一匹配打开/改规格时**自动写回 `type.line`（并同步该线的 `zone`）**；多条匹配不替用户挑；
  旧绑定不再匹配时有多条候选则清空，否则保留并标红 `Lxx ✗`。改截面/梁长/边中会立即重算。
- **「从布局导入」**：扫描布局里的前进产线，取每条线的聚合规格（截面/梁长/边中）生成梁型，
  **同规格只导一次**；已有数量不动；未设规格 / 混规格 / 线上没有模板位的线跳过。
  线的 `both` 边中能力导成「不区分」（它本来就接受空/边/中），`edge`/`mid` 原样保留。
  导入后仍走上面的唯一匹配自动绑线；按钮旁写明「新增 / 已有同规格 / 跳过」数量。
- **列宽**：两张 SpinBox 列固定 92px（SpinBox 固有最小宽 ≈91px）；标题和数据行必须逐列
  对齐，宽度写小会让后面的列整排左移。

### 数据

- 默认：`layout.json` 的 `process_times`（`{工序: [low, mode, high]}`）；
- 按梁型：`layout.json` 的 `type_process_times`（`{梁型 key: {工序: [low,mode,high]}}`）；
  某型没覆盖就继承默认。
- 自动保存 / 指纹 / 快照 / 试运行作废全部走现有布局链路。
- 生成：`ConfigFallback.apply_process_times_for_plan()` 按路线 key（= 梁型 key）选时间；
  legacy 路线用默认。
- **面板为准，AI 只改结构**：`ProcessTimeOverlay` 按 `[[routes.<梁型 key>]]` 的 key 选
  该型的覆盖，再按工序名覆盖 `process_time`；语义相等不改写原文；对不上 fail-closed。
  `PromptBuilder` 只列默认值 + 真正覆盖过的梁型/工序。
- 目录与默认值：`ConfigFallback.PROCESS_TIME_CATALOG`（绑扎 / 顶底板绑扎 / 模板 / 浇筑 /
  初凝 / 拆模 / 养护 / 张拉 / 压浆）；面板和生成器共用这一份。
- 校验：未知工序/未知梁型、缺项、非数字、`≤0`、`最快>常规>最慢` 都是硬错；
  删除梁型时工作台会清掉它的工艺覆盖。
- 换向时长仍由轨道属性里的「换向时长」控制，不进这个面板。

**验证**：`test_craft_dialog.gd`、`test_process_times.gd`、`test_process_time_overlay.gd`、
`test_process_panel.gd`。

---

## 14. 调度策略：能力与配额分开

**原则**：资源名只表达“能不能用、有几个”；“多个梁同时要同一个资源时谁先拿”是策略层。

| 层 | 问题 | 现在 |
|---|---|---|
| 能力 / 容量 | 一个池有几个胎架、能产什么规格 | 布局 → `ConfigFallback.line_contexts()` / `_build_scenario()` |
| 资源排队 | 多线争同一个池，谁先 | **FCFS（先到先得）**，`beamyard/policy.py` |
| 梁片放行 | 下一片梁先做哪个 | FCFS / EDD（既有 `dispatch`） |
| 移动体选择 | 用哪台龙门吊/台车 | 空闲优先（暂未策略化） |

- 后端策略接口：`beamyard/policy.py` 的 `make_policy(dispatch)`；`model._req()` 是唯一
  资源申请入口。FCFS 走裸 `request()`（与旧版逐位一致），EDD 保留既有优先级。
- **不要用切资源名的办法做配额**：`jig_<line>` 那种写法把策略问题写成了能力问题；
  以后要加“按线预留 / 轮转 / 优先级”，改策略层，不改资源键。
- 前端：左栏「调度策略」折叠段，第一期只读显示「资源排队：先到先得（FCFS）」；
  等策略接口稳定后再加下拉。
- 争用效果用现有指标看：`ResourceStats.avg_wait/max_wait/p95_wait/queue_avg/queue_max`
  （`beamyard/monitor.py`），试运行对比即可。

**验证**：`tests/test_policy.py`、`godot/tests/test_beam_spec.gd`（同规格两线共享胎架池）、
`godot/tests/test_crew_panel.gd`（左栏折叠段）。
