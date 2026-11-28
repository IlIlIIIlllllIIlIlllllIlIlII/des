# MVP：多梁型 + 模板规格绑定

> 状态日期：2026-11-27。分支：`feat/tj2-multitype`（未提交，改动在工作区）。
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

胎架只有一种站型 `jigs`，顶/底板是属性 `params.part`：

| `part` | 生成的资源 | 说明 |
|---|---|---|
| 空 | `jig_<line>` | 通用胎架（老模型） |
| `top` | `top_jig_<line>` | 顶板胎架 |
| `bottom` | `bottom_jig_<line>` | 底板胎架 |

- 同一线**只能用一种模式**：通用胎架，或顶板/底板胎架（两种可以同时画，也可以只画一种）；
  通用与顶/底板混用 = 硬错；
- 模板面板仍给三个快捷入口（胎架 / 顶板胎架 / 底板胎架），拖出来的都是同一个 `jigs` 站，
  只是预置了 `params.part`；
- 胎架按**梁长 / 截面**区分：箱梁、T 梁、双 T 的胎架不能混用；
- 本线模板声明了梁长/截面后，**每个胎架站也必须声明相同的梁长/截面**；
  缺规格或不一致 = 硬错；
- 声明了规格的线：胎架容量 = **画出来的胎架站数**（不再用每线 4 个的旧标定）；
- 老布局（没声明规格）保持每线 4 个，兼容既有标定；
- 顶/底板胎架只支持挂在有 `line_id` 的前进线上；单线 B32 旧链不支持。

**占用语义（MVP 简化）**：一片梁在 `rebar_bind` 同时占用本线画出的全部胎架
（只有顶板 → 占顶板；顶+底都画 → 两者都占），一直 hold 到台座来取骨架，
`release_jigs` 一起释放。没有单独建模“顶板/底板两路并行绑扎”，那需要后端
fork 支持跨步持有（见 `godot/TODO.md`）。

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
- 截面宽按默认表：小箱梁 2.5m（250cm）/ 单T梁 0.8m（80cm）/ 双T梁 2.0m（200cm）；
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
4. **胎架只区分梁长/截面，不区分边/中**；每线按资源种类各一个容量池，
   不区分单个胎架身份。顶/底板是两路并行绑扎 + 各自延续持有的明细留给后续
   （需要后端 fork 支持跨步持有）。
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
# Python（默认 302 通过，1 跳过 = 全量 e2e）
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
