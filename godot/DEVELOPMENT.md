# 预制梁场仿真 — Godot 前端开发文档（活文档）

> 本文件是 `des/godot/` Godot 前端的**开发蓝本与活文档**：实现按里程碑推进，本文件随实现同步更新。
> 后端为同仓库 `E:\WorkingProject\des` 的 Python（SimPy）离散事件仿真包 `beamyard`。
> 文档中标注【权威】的引用以后端源码为准，实现时以代码为准、本文为速查。
> 方案类文档（`PLAN_ui` / `PLAN_m3` / `PLAN_project`）见 **`PLANS.md`**；待办、定案与变更记录见 **`TODO.md`**。

---

## 1. 背景与目标

### 1.1 后端现状（必须理解的事实）
- 纯 Python（SimPy）仿真包 `beamyard`，CLI：`python -m beamyard.main run ...`。
- 配置为 **TOML 三件套**（也可合并为 `base.toml`）：
  - `scenario.toml` — 资源容量 + 行为/统计参数；
  - `process.toml` — 工序链 `[[routes.梁型]]` + `[[parallel.梁型.子名]]` + 轨道 `[tracks.*]` + 移动体 `[movers.*]`；
  - `demand.toml` — 需求 `[[demand]]` + 可选 `[install]` 架梁节奏。
- **后端没有 x/y 坐标**。场布是符号拓扑：
  - 资源 = 整数容量（计数池）；
  - 轨道（v1 仅环形 `ring`）= `positions`（命名节点，顺时针排列）+ `edges."A-B"`（相邻边米，**含末→首**）；
  - 移动体（龙门吊）= `[movers.X]` 的 `track` / `start` / `speed`（米/秒）。
- 复数配置键 → 单数工序资源键（`beds→bed`、`form_sets→form`、`storage_capacity→storage`、`gantry_cranes→gantry`、`rebar_stations→rebar_station`、`concrete_placers→concrete_placer`、`tension_jacks→tension_jack`、`grout_machines→grout_machine`）；`resources.*` 自定义资源键即工序里使用的代号。
- 时间单位全为**小时**；只有 `speed` 是 m/s、`edges` 是米。
- 后端已支持导出过程事件日志 `trace.json`（`--export-trace`，首个复现 rep0），README 明确"供游戏引擎渲染"。

### 1.2 三大功能
1. **拖拽快速布局（只承载"布局"）**：2D 画布拖拽摆场站/龙门吊、设每站容量，生成轨道环与规模参数 → 保存 `layout.json`。**只确定资源的位置与数量**；工艺流程/工艺参数不进入编辑器。
2. **AI 对话确定工艺并形成配置（迭代闭环）**：多轮对话同 Claude 确定**工艺流程与工艺参数**（工序链、每步加工时间、并行/串行、资源占用规则、调度策略等），产出三份 TOML；**试运行**在后端真跑一遍验证配置，出错/不满意则**再对话修订**，直至满足用户要求后确认落盘。无 Key/失败时**确定性模板兜底**。
   - 2026-11-30 起：**每步加工时间也可以由「工序用时」面板直接填**（三点，存 `layout.process_times`）；AI 只改工序结构，面板值会被覆盖回去。需求数量同样有「按梁型」面板。
   - 2026-12-01 起：用户可见的「工艺配置」入口改成 **`CraftDialog` 对话框**（顶栏按钮直接弹），
     内容是一张**规格工艺表**：一行一个梁型，需求字段 + 10 道工序单元格；工序用时按梁型覆盖
     （默认 `process_times` + `type_process_times`），点单元格编辑三点。AI 侧栏代码保留但该按钮不再进入。
   - 2026-11-29 起：产线列显示**可产性**（绿=唯一/黄=多条/红=无/灰=未设规格）。匹配用
     `ConfigFallback.line_context_accepts_type()`，与 `build()` 的硬错同口径；唯一匹配会**自动
     写回 `type.line`**，多条不自动挑。两列 SpinBox 固定 92px 以免标题与数据行错位。
   - 同日：「从布局导入」按钮扫描前进线的聚合规格生成梁型（同规格去重、不动已有数量）；
     未设规格/混规格/没有模板位的线跳过，结果写在按钮旁。
   - 同日：胎架声明规格后**按规格全场共享** `jig_<len>_<sec>`（不再按线切），
     可以自由放置、不要求挂前进线；同规格的线共用容量，争用先走 FCFS。
     排队策略单独放在 `beamyard/policy.py`，左栏「调度策略」只读展示；
     以后加优先级/预留/轮转只改策略层，**不再把配额写进资源名**。
   - 同日：移动台座返回简化成 **龙门吊 + 停车区**（布局 `pallet_return_mode`，空 = 旧模型）。
     停车区**按米动态占位**：`resources.parking_<zone>` 存返回线总长，每台车按自己的
     `length_m` get/put 空间（混规格不会算错）；空台座搬运路线步带 `empty_by_gantry`
     （0h、不占轨道段、不计走行），头端 `xfer_head` 在新模式下不生成。
     后端每台台座一个常驻代理 + `simpy.Container`；
     返回线长度 0 或无返回线是硬错。同区同规格台座共池 `pallet_<zone>_<len>_<sec>`，
     跨线派工时由龙门吊 0h 搬到目标线（运行时改 `_mover_track`，不改配置）。
     **单轨 first-reachable 阻挡未做**（每线单点候选，暂无验收场景）。
     设计/遗留见 `docs/PALLET_RETURN.md`、`docs/PLAN_PALLET_RETURN.md`。
   - 同日：工艺配置新增**可视化流程编辑 MVP**（`docs/PLAN_CRAFT_UI.md`）：
     项目级 `craft.json`（`CraftPlan`/`CraftFlow`/`CraftStep`），工艺配置里按
     规格→产线列出流程（工序默认折叠，可同时展开多条）；一行一道工序，资源=完整占用集合；
     支持创建标准流程、改时长/设备/人力、2a/2b 并行、复制为新流程、校验。
     `CraftFlowCompiler` 把标准台车流程编译成现有 `RouteStep`（与 `_build_pallet_route`
     等价性测试通过）；没有 `craft.json` 的工程输出逐字节不变。
     版面是**一张层级树**：规格组（规格 + **规格数量**）→ 产线（只读分配）→ 工序
     （默认折叠，可同时展开多条）；旧的“工序用时格子”已移除，流程行的三点时长取代。
     规格数量存 `DemandPlan.spec_qty`（键 = 梁长|截面|边中）；多线规格待分配只在状态栏提示。
     欠账：自动搬运/等待的灰色只读行未在 UI 显示。
3. **施工流程渲染**：Godot 内一键运行后端导出 trace.json → 按时间轴回放整个施工过程（梁体移运、龙门吊沿环移动、资源占用格、工序进度）。

### 1.3 已定决策
| 项 | 决策 |
|---|---|
| 渲染视角 | **2D 俯视图** |
| 技术栈 | **Godot 4.x + 纯 GDScript**，无第三方插件 |
| 配置生成 | **嵌入 Godot 的 Claude API**（用户自备 Anthropic API Key，存 `user://` 不进仓库）+ 确定性兜底 |
| 前后端衔接 | **前端一键运行**（`OS.execute` 后台线程调用后端） |
| 项目位置 | **`E:\WorkingProject\des\godot\`**（同仓库子目录） |
| 坐标系 | 后端无坐标 → 前端 `layout.json` 提供坐标；生成的 TOML 仍为符号拓扑+米制边长 |
| 拖拽范围 | **只做布局（位置+数量）**；工艺流程与工艺参数由 **AI 多轮对话**确定 |
| 迭代闭环 | 对话生成 → **试运行**（真跑后端）→ 不满意再对话修订 → 满意后确认保存 |

---

## 2. 整体架构

### 2.1 数据流

> **2026-09-21 起：一个项目 = 一个文件夹。** 下面这张图里的
> `results/<name>/stage/` 与 `config/<name>/` **是旧的两处落盘**，
> 现在都在 **`projects/<项目名>/`**（或用户另选的任意目录）里，由 `<根>/project.json`
> 当哨兵认。旧路径**仍然能读**（入库样例 `config/raceway_demo` 等靠它），
> 但**新代码不再往那儿写**。详见 `PLAN_project.md`。

```
[启动页 ProjectPicker]           选项目 → 选方案（没有就新建；方案可从现有的复制）
        │ 只设 AppState，再 change_scene
        ▼
[布局编辑 Workbench 编辑态]      拖拽摆站、生成环线；只确定资源位置+数量
        │   ← 之后**每次改动自动写盘**（`Workbench._autosave_tick()`）
        ▼
<项目>/demand.json（**制梁计划：项目级，所有方案共用一份**）
   ↑ 右栏「需求与工艺」读写它；生成 `demand.toml`（前端只写不读）

<项目>/<方案>/layout.json（坐标/rails，编辑器↔渲染器共用）─ 提供"布局硬约束"
        │
        ▼
[工艺配置 AiPanel]  ◀──▶ 多轮对话（工艺流程/工艺参数，可一键带错修复）
        │ 每轮产出三份 TOML ──暂存──▶ <方案>/stage/
        ▼
[试运行 RunJob] python -m beamyard.main run ...（读 stage 三份文件，--out 本次 run 目录，--export-trace）
        ▼ 展示 退出码 + report.txt + stderr 尾部 + trace 是否生成
   退出码≠0 / 不满意 ──再对话（手动 或 一键"带错误修复"）──▶ 重新生成，回到上方
        ▼ 用户满意
确认保存 ──▶ <方案>/（三份 TOML + generated.json + generated_layout.json 存档）
        ▼ 可选
[回放 ReplayPanel] 读 <方案>/runs/<戳>/trace.json(+它旁边的 layout.json) → 时间轴回放
```

**每次试运行留一份** `runs/<戳>/`（`trace.json` + `report.txt` + **当次那份 `layout.json`**）。
回放面板在本方案内选历史；**它只认当前方案**，不再去 `results/` 里捡别人的产物。

> **两层各自的归属**（2026-09-21 定）：
> | | 属于谁 | 为什么 |
> |---|---|---|
> | 制梁计划（`demand.json`） | **项目** | 它是**工程**的属性；换个布置不该换需求，而且两套布置要在同一份需求下比才有意义 |
> | 布局 / 工艺配置 / 回放产物 | **方案** | 它们描述的正是"这一套布置"本身 |
> | 架梁节奏 | **项目**（计划的一部分） | 跟需求同属"制梁计划" |

### 2.2 模式与场景切换

> ⚠ **本节是主菜单时代的写法，已经作废。** 主菜单第 4 批取消了，四个入口并成
> **一块画布上的三个模式**（见 `PLAN_ui.md`）。下面那些 `Main.tscn` / `scenes/generate/` /
> `scenes/viewer/` 路径**在磁盘上都不存在了**；`scenes/editor/LayoutEditor.tscn`
> 那个兼容壳也在 2026-09-20 删掉了（界面搬进 `Workbench.tscn` 之后它只剩一层间接）。
> ~~现在唯一的入口是 `scenes/workbench/Workbench.tscn`~~ —— **2026-09-21 又变了一次**：
> 主入口是 **`scenes/picker/ProjectPicker.tscn`**（选项目 → 选方案），选完才 `change_scene`
> 进工作台。工作台**仍然能直接实例化**（给一份空场地）—— 18 个测试/工具脚本走的就是那条路，
> 见 `project_picker.gd` 头注释里"为什么选择页是独立场景"。

- 单一 Godot 工程，三个模式共用一块画布：
  - 布局编辑（默认）→ `scenes/workbench/Workbench.tscn`
  - 工艺配置 → 同上，`set_mode(WorkbenchMode.M.AI)`
  - 施工回放 → 同上，`set_mode(WorkbenchMode.M.REPLAY)`
  - 设置 → `scenes/workbench/SettingsDialog.tscn`（**模态弹窗，不是第四个模式**）
- 跨场景共享状态放 Autoload：
  - `AppState`（当前布局、项目/方案根、制梁计划、模式切换请求）
  - `KeyStore`（`user://settings.cfg`：API key / 模型 / python 路径 / 代理 / open_console）
  - 后台任务（`ChatJob` / `RunJob`）**不走 autoload**：由 `GenerateSession.tick()` 每帧轮询；`Jobs` 单例已于 2026-11 清理删除。

### 2.3 目录结构（目标态）

```
godot/
  project.godot
  icon.svg
  autoload/    app_state.gd / key_store.gd / jobs.gd
  scenes/picker/
    ProjectPicker.tscn|.gd     **启动页**（`run/main_scene`）：选项目 → 选方案
    NewSchemeDialog.tscn|.gd   新建方案：空白，或从现有方案复制
  scenes/workbench/            ← 工作台（选完方案才进来）
    Workbench.tscn|.gd         入口，也是 project.godot 的 run/main_scene
    workbench_mode.gd          三个模式的定义（**不是** .tscn）
    yard_canvas.gd             画布本体；`GridLayer` / `TrackLayer` 是它的**内部类**
    AiPanel.tscn|.gd           模式二的右栏
    ReplayPanel.tscn|.gd       模式三的面板
    ReplayTimeline.tscn|.gd    底部时间轴（要铺满窗口宽，所以单独成场景）
    SettingsDialog.tscn|.gd    模态弹窗
    NewProjectDialog.tscn|.gd  「给项目起名」（拖下第一个资源时弹）
    ConfirmDialog.tscn|.gd     通用确认框（全仓库唯一一个）
    OpenProjectDialog.tscn|.gd 「打开项目」
  scenes/editor/
    station_node.gd            画布上"一个站"的画法（编辑态用；回放态自己另画一份）
  scripts/
    data/      station_def.gd yard_layout.gd layout_io.gd scenario_params.gd
               route_step.gd track_def.gd mover_def.gd demand_row.gd run_config.gd
    io/        toml_writer.gd
    trace/     trace_doc.gd replay_controller.gd rail_path.gd
    claude/    chat_client.gd prompt_builder.gd generate_session.gd config_fallback.gd
               chain_assembly.gd section_gate.gd chain_digest.gd provider_presets.gd…
    net/       chat_job.gd
    sim/       paths.gd parse_gate.gd run_job.gd
    util/      generator_util.gd ui_style.gd input_registry.gd msdf_font.gd
  resources/
    docs/      config_schema.md      # 蒸馏后的配置 schema（AI system prompt）
    themes/    app_theme.tres        # SystemFont("Microsoft YaHei")
    （**配色与字号的唯一出处是 `scripts/util/ui_style.gd`** —— 见附录 D 第 4 条：
      不进 `.tscn`、不进主题的散字面量）
  tests/       见附录 B（`test_*.gd` 才会进批量循环）
```

> **界面该静态还是动态** —— 见附录 D。一句话：
> 结构在设计时知道的 → `.tscn`；条数由数据决定的 → 代码。

### 2.4 中文字体
Godot 默认字体无 CJK 字形。主题 `themes/app_theme.tres` 用 **SystemFont**（名字串 `Microsoft YaHei`，加后备 `SimHei/DengXian`），不打包字体文件。

---

## 3. `layout.json` schema（v1）

编辑器模型 `YardLayout`（含 `StationDef`）的持久化格式。**坐标单位：`pos_px` 为编辑空间像素；世界/米制 = `pos_px × scale_m_per_px`。** 编辑器默认 `scale_m_per_px = 1/12`（即 12 px/米），资源/轨道/网格统一用这一换算。

```json
{
  "version": 1,
  "name": "demo_ring",              // 方案名 == 配置目录名 config/<name>/
  "scale_m_per_px": 0.0833,         // 1/12：编辑器默认 12 px/米
  "stations": [
    {"id": "rebar", "type": "rebar", "pos_px": [120, 340], "label": "钢筋加工区"},
    {"id": "bed",   "type": "bed",   "pos_px": [420, 120], "label": "制梁台座"}
  ],
  "ring": {
    "track": "ring",
    "order": ["rebar", "bed", "storage", "truck"],
    "edges": {"rebar-bed": 150.0, "bed-storage": 200.0, "storage-truck": 80.0, "truck-rebar": 180.0}
  },
  "movers": [{"id": "gantry1", "track": "ring", "start": "rebar", "speed_mps": 0.5}],
  "demand": [{"beam_type": "B32", "qty": 3, "release_time": 0.0, "due_h": null, "install_h": 960.0, "beam_id": ""}],
  "process_brief": "B32 箱梁：绑扎 12h，浇筑 5h，养护 72h，张拉压浆在移梁前完成"
}
```

字段约定：
- `stations[].id`：蛇形命名，**即轨道位置名**（`positions` 元素）。`type` ∈ `bed|jigs|rebar|curing|storage|truck|mover|equipment`。
- **一个站 = 一个单位**：要 2 个台座就在画布上摆 2 个站。`capacity` 字段已于 2026-09-17 **退场**
  （从前它和"按站计数"是两套口径：文件里写 `capacity: 6` 表示 6 个存梁台座，而主路径压根不看它、
  按站数算成 1 —— 同一个数字两处不是一个意思）。老文件里若还写着 `capacity > 1`，
  载入时会进 `YardLayout.load_warnings` 并由编辑器弹出来，**不静默按 1 处理**。见 `TODO.md` 第 15 条。
- `ring.edges` 键形如 `"a-b"`，相邻节点（含末→首）各 1 条。导出的 `positions` 用 `ring.order`；`edges` 值 = 两点像素距离 × `scale_m_per_px`。

### 3.1 场站类型 → 场景容量映射（生成 scenario.toml 用）

**数量一律 = 该类型在画布上的站数**（一个站 = 一个单位，见上面的 `capacity` 退场说明）。

| 场站 type | 生成的 scenario 键 | 说明 |
|---|---|---|
| `bed` | `beds` | 制梁台座数（常为瓶颈） |
| `storage` | `storage_capacity` | 存梁台位数（**按位建模**时改用各站自己的 `resources.<站id>`，此键置 0） |
| `rebar` | `rebar_stations` | 钢筋加工区工位（另生成 `resources.rebar_crew`） |
| `jigs` | `resources.jig`（单线）/ `jig_<line>`（多线） | 胎架；`params.part=top/bottom` 时改出 `top_jig_<line>` / `bottom_jig_<line>`；同一线不能与通用胎架混用 |
| `curing` | `resources.curing_shed` | 蒸汽养护棚（**按位建模**时改用各站自己的 `resources.<站id>`） |
| `equipment` | `form_sets` / `concrete_placers` / `tension_jacks` / `grout_machines` | 一组独立 SpinBox 设值 |
| `mover` | `gantry_cranes`（=0）且写 `[movers.X]` | 有龙门吊时走显式 mover；`gantry_cranes` 池置 0 |
| （无 mover） | `gantry_cranes = N` | 兜底工序用抽象 `gantry` 池 |

自定义资源中文名（`resource_labels`/`resource_labels_short`）在生成时一并输出（默认名见 `resources.label`）。

---

## 3A. 轨道优先编辑器模型（v3，用户确定）

### 现场模型
- 龙门吊轨道与台车轨道都是**真实的直线轨道**（不是折线多边形）；环形梁场 = 多段直线轨拼接成环，龙门吊工位确定。
- **轨道是基本单位**：台座、模板、养护棚、存梁台座都**依附在轨道上**；胎架自由摆放。
- 资源 = **一个个实体单位**（容量 = N → 画/放 N 个对象，不写"节点容量 N"）。

### 编辑器交互（v3）
| 元素 | 交互 |
|---|---|
| 直线轨道 | 专用"轨道"工具：拖两端点生成一段真实铁轨（双线+枕木视觉）；可拼环/拉直线。**龙门吊轨道与台车轨道都是"先铺轨"** |
| 移动台座 / 模板 / 养护棚 | **点击轨道添加**，位置沿轨（offset）；**一个正向轨道各限 1 个**（校验）；台车=沿该轨的移动体 |
| 存梁台座 | **n×m 矩阵输入**批量铺网格，每个是独立实体可单独选中 |
| 胎架 | 自由拖放（不依附轨道） |
| 龙门吊 | **先铺龙门吊轨道 → 再在轨道上放置龙门吊移动体**（位置/速度可调；可多台） |
| 台车返回 | **同线折返**（v3 实现）；真·共用回环仍记 TODO |

### 布局硬规则：资源不可重叠（v3，用户确定）

- **判定矩形 = 画出来的框**：`StationNode.geom_rect()`（= `plan（米）× px/米`，带 **96×68 px 显示保底**）。
  判定与显示用同一套矩形 ⇒ "看到的重叠就是违规"，不会出现"看着没叠、判定说叠了"。
- **唯一例外**：`移动台座(pallet) × 模板(form)`、`移动台座(pallet) × 养护棚(cure)` 允许重叠 ——
  台座沿轨道经过它们，本来就要穿过去。其余组合（含同类之间、台座×存梁台座）一律禁止。
- **违规处理（硬约束）**：拖动中实时把框标红；松手时若仍重叠 → **回退到拖动前的位置**并提示与谁重叠。
  放置、存梁矩阵布置、属性面板改坐标/尺寸同样拦截（矩阵是整批预检，任一格冲突则整批不铺）。
- **保存前兜底** `_check_overlap_all()`：手写 / 旧文件可能已经重叠，只告警不阻断。
- **连带修正**：`_place_storage_matrix` 的步长原本按真实平面尺寸算（storage 2.6m 深 = 31.2px），
  而画出来的框有 68px 保底 → 相邻两行视觉重叠。现改用 `StationNode.geom_size_wh()`（与显示一致）+ 12px 间隙。
- 规则的回归见 `tests/test_overlap.gd`（含"用户布局 `config/raceway_demo` 零冲突"这条防误伤断言）。

**v3 编辑器数据流（轨道优先）**：`rails[]`（直线轨道，kind=gantry/pallet）为唯一几何权威 →
站点挂在 rail+offset 上（台座/模板/养护/台车/龙门吊=移动体附轨）→ `build_tracks_from_rails()`
推导出 DES 的 `tracks[]`（龙门吊环=多段 gantry rail 拼合；台车正线=折叠环）→ 连同 mover_pools
交给兜底/ AI 生成配置。

### v3 ↔ DES 映射（关键机制）
- **同线折返 = 折叠环**：一条正向直线 `load→form→cure` 在后端表示为一条"就地折返的环"：
  `positions = [load, form, cure, cure_r, form_r, load_r]`（`_r` 节点与正向节点同一 2D 位置），
  边：`load-form / form-cure / cure-cure_r(换向台 1~2m) / cure_r-form_r / form_r-load_r / load_r-load(换向台 1~2m)`。
  台车 mover 沿环走 → 视觉即"走完终点、折返回起点"（后端仍只顺时针走环，零后端改动）。
- **单线独占**（1 台车/1 模板/1 养护棚）：编辑器按轨道校验同类 ≤1；挂轨资源容量=1。
- **存梁 n×m**：每个存梁台座实体 → `storage_capacity += 1`；实体 id 记入轨道节点（存梁位名），容量=个数。
- **胎架自由**：仅容量资源（top_jig/bottom_jig），不入轨道节点。
- **龙门吊两轨体系**：gantry 轨（mover：龙门吊）+ 台车轨（mover：palletN，pool：pallet）。

### 端头换向（v3.2，用户确定：只有摆渡车与龙门吊两种形式，没有转盘）

**判定**（`GeneratorUtil.transfer_end_mode()`，编辑器与生成器共用）：
- 该端有**横移轨**（`role=="xfer"`）→ `xfer_car`（横移台车/摆渡车换向）；
- 否则有龙门吊 → `gantry`（龙门吊把台座从前进轨吊到返回轨，之后台座继续沿返回轨走）；
- 都没有 → `none`（生成时给明确警告）。

**头/尾端归属**：端头基准由**工艺线轨**（`role ∈ {forward,return}`）决定，与铺轨主方向一致 ——
横向铺轨（`Σ|dx| ≥ Σ|dy|`）时端头在左右、基准线是**竖直线**；纵向铺轨时端头在上下。
横移轨按其中点在端头轴上的坐标归到 head/tail 端。

**摆渡车模式**（有横移轨）
- `scenario.toml`：`resources.xfer_car_head = N`、`resources.xfer_car_tail = N`
  （N = 该端「装置台数」，默认 1），带中文名「头部/尾部横移台车」。多线共用同一端装置 → **排队瓶颈**。
- `process.toml`：`xfer_tail`（正线走完）、`xfer_head`（卸梁之后，空台车回起点）两步，
  `acquire = ['xfer_car_*']`、`process_time = 换向时长(分)/60`（默认 10 分钟）。
  **不写 `hold`** → 依据 `model.py:553-560`，步末自动释放，天然是"占用装置 → 换向 → 让出"。
- 锁序安全：梁全程持有 `bed`(锁序 1)，换向装置是自定义资源（锁序 ≥8），递增合法。

**龙门吊模式**（无横移轨）
- `process.toml`：`xfer_tail` 是 `move` 步（`from`=正线末站，`to`=返程线首站），
  占用龙门吊 mover → 吊运期间的其它吊运排队。
- 前提：两个节点必须都在龙门吊环的 `positions` 内（`_build_non_pallet_rings` 投影 `SERVED` 站点）；
  否则生成警告并跳过换向步。
- **空台车头端回程**：后端表达不了"吊运空台车"→ 暂按沿环空驶近似（见 `TODO.md` §2）。

**环几何（口径已更新）**：环上每条边的长度 = **沿物理轨道走出来的路径长度**，
由 `RailPath`（`scripts/trace/rail_path.gd`，与回放共用同一套图）算出，不再是两点直线距离。

- 为什么改：旧口径把"站点 → 线尾 → 横移轨 → 返回线 → 横移轨 → 线头 → 起点"这一整段
  （台车的**回程**）丢掉了 —— 返回线一旦不挂站点，回程就只剩 1 米；跨线段也成了斜穿场地的假边。
- **闭环那条边（末站 → 首站）强制绕返回线**（`RailPath.path_via_return`）：
  最短路径会从线尾横移轨抄近路、倒着退回另一条线，而跑道的实际流程必须走返回线。
- 真实换向时间（摆渡车作业 / 龙门吊吊运）仍由工序里的换向步承担；横移轨本身的**走行距离**
  是真实轨道长度，照算不误。
- **回放必须走同一条路径**（`trace_viewer.gd` 的 `_seg_path` + `_wrap_pairs`），
  否则画面距离和仿真时长对不上。

> 折叠环（多线合并成一条环）本身是**既定取舍**，不是遗漏：后端静态工序链 + 池校验
> （`model.py:207-212`）不允许"每线一套节点名"。依据与残留代价见 `TODO.md §1`。

**编辑器**：横移轨属性面板有「换向时长（分钟）」「该端换向装置台数（多线共享）」；
改一条 → **同一端全部同步**。「自动横移」会把各前进线端头沿轨滑到与返回线端点垂直处
（对齐端头基准线），并清掉上次自动生成的横移轨再重建 → **可重复点击，不堆叠**。

**实测**（夹具 `tests/fixtures/raceway_xfer.layout.json` / `raceway_gantry.layout.json`）：
两模式均后端 `run` exit 0；把换向时长调到 30h 时，尾部横移台车利用率 37%、
队长峰值 1、p95 等待 24.6h —— 共享卡口的串行排队确实可见。

### ⚠ 后端锁序约束（移动台座实现时的关键坑，已实测）
后端用**全局锁序**防死锁：任何一次 acquire 的资源下标必须 > 当前已持有的最大下标。
- 内置资源下标：rebar_station(0) bed(1) form(2) concrete_placer(3) tension_jack(4)
  grout_machine(5) gantry(6) storage(7)，自定义资源（胎架/养护等）追加在后（≥8）。
- 后果：**"持胎架(高序)同时申请 bed(低序)"不合法** → 台车模型必须**先 release 胎架**再
  `mount_pallet`（acquire bed）；等待台车时的"骨架占胎架阻塞"因此外化为 **mount 队列阻塞**，
  而非物理占胎架。若坚持"等待时仍占胎架"，需后端放宽锁序（记 TODO）。
- 台车槽位以 **bed**（最低锁序）承载骑乘：bed 容量 = 台车数；生产资源在其后按递增序获取，
  pallet 池 move 的池名追加在锁序最末，天然满足递增。
- 实测：折叠环 + bed=台车数 + 池派工（最近取件点 + 平局按累计走行最少）→ 8 梁 5 台车端到端 exit 0，
  产成 135~328h、架梁满足率 100%、台车负载均衡。

### layout.json v3 增补（示意）
```
"rails": [ {"id":"pallet_line_1","kind":"pallet","ends":[[x0,y0],[x1,y1]]},
           {"id":"gantry_rail_1","kind":"gantry","ends":[[x0,y0],[x1,y1]]}, ... ],
"stations": [
   {"id":"load1","type":"load","rail":"pallet_line_1","offset_m":0.0},
   {"id":"form1","type":"form","rail":"pallet_line_1","offset_m":120.0},
   {"id":"cure1","type":"cure","rail":"pallet_line_1","offset_m":240.0},
   {"id":"pallet1","type":"pallet","rail":"pallet_line_1","offset_m":10.0,"speed_mps":1.0},
   {"id":"jigs1","type":"jigs","pos_px":[..], ...},                       // 自由站
   {"id":"storage_slot_1","type":"storage","grid":[0,0], ...} ],          // 存梁矩阵实体
"storage_grid": {"origin_px":[x,y],"rows":4,"cols":3,"spacing_px":80},
"rails_order": {"gantry":["gantry_rail_1", ...]}                          // 多段拼接顺序
```

---

## 4. TOML 写入器规范（`toml_writer.gd`）— 高风险区

**唯一权威：`beamyard/config.py` 的序列化函数 `_build_scenario_lines` / `_build_routes_lines` / `_build_parallel_lines` / `_build_tracks_lines` / `_build_movers_lines` / `_build_demand_lines`（617–850 行左右）。** 生成的文本必须能被 `tomllib`（`config.py` 解析路径）原样读回。

### 4.1 repr 规则
- `repr_str(s)`：Python repr 语义 —— CJK/chars 原样；含 `'` 不含 `"` 用双引号；否则单引号（`\'` 转义内部单引号）；反斜杠转义。
- `repr_float(f)`：整值 → `"12.0"`；否则去尾零（`150.0`、`0.5`、`960.7222`…）。
- `repr_list(arr)` → `['a', 'b']`；空 → `[]`。
- bogus key 带引号：`edges.'rebar-bed'`（含 `-` 需要引号）、`resources.curing_shed`（纯 token 不引号）。

### 4.2 `[scenario]` 段输出顺序
```
[scenario]
name = '...'
rebar_stations = N      # 8 个平铺容量，按 ScenarioParams 字段序
beds = N
form_sets = N
concrete_placers = N
tension_jacks = N
grout_machines = N
gantry_cranes = N
storage_capacity = N
truck_out = true
completion_event = 'storage'   # 'storage' | 'ship'
dispatch = 'fcfs'              # 'fcfs' | 'edd'
(可选) install_start / install_per_day
horizon = <float> | 省略(null)
seed = 42
replications = 1
collect_detail = true
debug = true
resources.<key> = N            # 自定义资源
resource_labels.<key> = '...'
resource_labels_short.<key> = '...'
```

### 4.3 `[[routes.<梁型>]]` 段（`process.toml`）
每一步字段输出顺序（与 `_build_routes_lines` 一致）：
- 普通步：`name` → `process_time`（float 或三元素三角分布 `[low, mode, high]`）→ `acquire` → `hold` → `release` → `release_at`（默认省略）→ 可选 `wait_until` / `wait_free`。
- 并行 fork 步：`name` → `process_time = 0` → `parallel = ['sub1', 'sub2']`。
- 移梁 move 步：`name` → `process_time = 0` → `move = { mover = 'gantry1', from = 'rebar', to = 'bed' }`（`from` 可省；`mover`/`to` 必填）。
- `[[parallel.<梁型>.<子名>]]` 子路线步字段同普通步。

### 4.4 `[tracks.]` / `[movers.]`
```
[tracks.ring]
kind = 'ring'
positions = ['rebar', 'bed', 'storage', 'truck']
edges.'rebar-bed' = 150.0   # 每个相邻对一条，含末→首（缺任一 → 后端硬报错）
edges.'bed-storage' = 200.0
...

[movers.gantry1]
track = 'ring'
start = 'rebar'
speed = 0.5   # 米/秒
```

### 4.5 `[[demand]]` 段
- 相同 `(beam_type, release_time, due_h, install_h)` 且无显式 `beam_id` 的行合并为一个 `qty` 块（后端自动编号 `B32-001...`）。
- 有显式 `beam_id` 的行逐条输出 `beam_id` 块。
- 可选 `[install]`：`start_h = 240.0`、`per_day = 1.0`。

### 4.6 内置校验（对齐后端 `StepDef.__post_init__` 与轨道/移动体验证）
- `release_at ∈ {end, start}`；`wait_until ∈ {"", install}`。
- `hold ⊆ acquire`。
- parallel 步与 move 步：`process_time == 0` 且不带 acquire/hold/release。
- move 步：`mover` + `to` 在 `track.positions`；`from` 可选。
- `positions` 长度 ≥ 2、唯一；全部相邻边存在且 > 0；`mover.start ∈ positions`。
- `parallel` 元素非空；`[[parallel.<type>.<sub>]]` 的 `<sub>` 与 fork 步引用一致。

---

## 5. AI 对话式配置生成（`scripts/claude/`）

### 5.0 设计原则
- **分工**：拖拽只做**布局**（资源位置 + 数量）；**工艺流程与工艺参数**（工序链、每步加工时间、并行/串行、资源占用规则、调度策略如 `dispatch='edd'` 等）由用户与 Claude **多轮对话**确定并最终形成配置。
- **闭环**：对话出配置 → **试运行**（真跑后端验证）→ 用户检查 → 不满意**再对话**修订（可一键带错误让 AI 修复）→ 再试运行 → 满意后确认保存。
- Claude API 无状态：每次请求整体带上对话历史 `messages`；系统提示（schema + 布局硬约束）恒定不变。
- 确定性兜底（`config_fallback.gd`）仍可用作**对话起点**（无 Key/首次空对话时一键生成基础三件套）。

### 5.1 对话状态（`claude_client.gd`）
- 恒定 `system`：schema 文档 + 布局硬约束（见 5.3），一次构建、全程复用；
- `history: Array[{role, content}]`：累积多轮（用户要求、助手工艺方案、后续修改指令）；每轮把 `history + 本轮` 整体发给 Claude；
- `staging_dir = results/<name>/stage/`（gitignored）：每轮生成的三份 TOML 落此供试运行读取；确认后才拷贝到 `config/<name>/`；
- 上下文管理：`history` 仅保留最近 N 轮（如 12 条），避免随轮次无限膨胀。

### 5.2 system prompt（打包资源 `resources/docs/config_schema.md`）
1. 三文件精确语法 + **逐字示例**（取自 `_build_*_lines` 输出形态）；
2. 校验规则清单（= 4.6 节）；
3. demo_ring 三文件全量示例；
4. 输出协议：助手回复 = 一段工艺方案说明 + 恰好三段 fenced `scenario.toml` / `process.toml` / `demand.toml`；
5. 角色设定：你是**梁场工艺配置助手**——只围绕工艺流程与参数出方案；布局数值不可改动；配置必须能被 `python -m beamyard.main run` 直接解析运行。
稳定内容置于最前，`cache_control:{type:"ephemeral"}` 断点。

### 5.3 布局硬约束（置入 system 尾部，恒定）
```
## 布局硬约束（禁止改动）
<布局派生全部数值：各 capacity（beds / form_sets / ... / resources.* 逐一列明）、
 轨道 positions + edges(米)、movers、demand 每行>
只能使用以上数值；不得增加、删除或变更任何一项。
若用户想改变容量或需求 → 建议用户回到布局编辑器修改，AI 不代改。
```

### 5.4 多轮生成（`claude_client.gd` + `prompt_builder.gd`）
- `generate_initial(chat_text)`：首轮 = 用户对工艺的完整描述（布局硬约束已并入 system）；
- `follow_up(text)`：追加一条 user 消息（修改意见，或"按上次试运行错误修复"）后请求；
- Claude API 调用（Godot `HTTPRequest`）：
  - `POST https://api.anthropic.com/v1/messages`，头 `x-api-key` + `anthropic-version: 2023-06-01` + `content-type: application/json`；
  - 体：`{model, max_tokens:12000, system:[{type:"text",text:<schema_md>,"cache_control":{"type":"ephemeral"}}], thinking:{type:"adaptive"}, output_config:{effort:"high"}, messages: history+本轮}`；
  - **不发送** `temperature`/`top_p`/`top_k`/`budget_tokens`（Opus 4.8/Sonnet 5 下 400）；默认模型 `claude-opus-4-8`，`KeyStore` 可改；
  - 响应：取 `content[]` 中 `type=="text"` 拼接（忽略 `thinking`）；`stop_reason` 为 `refusal`/`max_tokens` 时提示；
  - 超时 ≈180s；非 200 → 解析 `error.message`；401/403 → 提示 Key；429/5xx → 按 `retry-after` 重试 1 次；400 → 展示 message。
- 返回处理（`claude_io.gd`）：
  - `extract_fences()`：按 fenced 标签（`scenario.toml` / `process.toml` / `demand.toml`）提取三段 TOML，无标签按出现顺序补位；失败则展示原文以便复制；
  - 三段写入 `staging_dir/scenario.toml` / `process.toml` / `demand.toml`；
  - `scenario_scanner` 比对布局硬约束（8 平铺容量 + `resources.*`），不一致 → 弹窗警告并要求确认（**不静默回写**）；
  - 助手可读的工艺方案文本（去掉 fence）追加进 `history` 供下轮引用。

### 5.5 试运行与迭代闭环（对话框内）
1. **"试运行"** → `RunJob` 跑后端（读 `staging_dir` 三份文件）：
   `python -m beamyard.main run --scenario <stage>/scenario.toml --process <stage>/process.toml --demand-file <stage>/demand.toml -r 1 --out <stage>/out --export-trace <stage>/out/trace.json`
   （后台线程 OS.execute + working_directory=REPO_ROOT）
2. **结果面板**展示：退出码、report.txt 摘要（产能/瓶颈/梁数）、stderr 尾部、trace.json 是否生成、警示（若 scanner 曾告警）。
3. 退出码 ≠ 0 或结果不满足用户 → 两条路：
   - 手动继续对话描述修改需求；
   - **一键修复**：自动把 stderr/解析错误尾部作为新 user 消息发给 AI，请其修正并重新生成。
4. 满意 → **"确认保存"**：三份 TOML 拷贝至 `config/<name>/` + 写 `layout.json` 副本；可选直接进 TraceViewer 加载刚生成的 trace。

### 5.6 确定性兜底（`config_fallback.gd`）
- scenario.toml：按 3.1 映射直出（`ScenarioParams`）；
- demand.toml：按 `layout.demand_rows` 直出（`_build_demand_lines` 语义）；
- process.toml：内置 demo_ring B32 全链模板（`config_fallback.gd` 代码内）+ 布局的 tracks/movers/move 步适配（无 jigs 用普通链；无 mover 跳过 move 步；缺自定义资源自动补容量 1 并提示）；
- 用于无 Key/首次空对话一键生成基础三件套（对话起点）；同样可试运行验证。

---

## 6. trace.json 回放设计（`scripts/trace/`）

### 6.1 trace 结构速查（后端 `beamyard/trace.py` 权威）
`{"meta": {...}, "events": [...]}`
- `meta`：`version`（**当前 5**）、`scenario`、`time_unit="hour"`、`horizon_h`、`seed`、`completion_event`、`beams[]{id,type,release_time_h,due_h,install_h}`、`resources{key:{cap,label}}`（含 mover 与轨道段 `ring:A-B`）、`tracks{name:{kind,positions,edges}}`、`movers{name:{track,start,speed_mps}}`、`mover_stats`。
- `events[]` 已按 `(t, 类型稳定序, beam)` 排序；每个 `{t, type, ...}`：

| type | 附加字段 | 回放用途 |
|---|---|---|
| `beam_step_start` | `beam, step`（+ `dh`） | 工序进入（进度窗口起点） |
| `beam_step_end` | `beam, step`（+ `dh`） | 工序结束（进度窗口终点） |
| `occ_acquire` | `resource, beam`；**轨道段**再加 `step, frm, to`（+ `dh`） | 梁占资源第 1 空闲格 / mover 占段 |
| `occ_release` | `resource, beam` | 释放（未闭合以 makespan 补齐） |
| `wait_queued` / `wait_served` | `resource, beam, step`（+ `dh`） | 排队标记 / 出队 |
| `load_attached` | `load, kind, carrier`（+ `node`=取件点） | 荷载上车（**谁载着谁**的直接来源） |
| `load_detached` | `load, kind, node`（=落点） | 荷载放下 |
| `load_placed` | `load, kind, node`（=所在节点） | 荷载**停在**某个节点（工序陈述，如"骨架在胎架上"） |
| `beam_produced` | `beam` | 产成高亮 |
| `beam_shipped` | `beam` | 装车（梁移出，卡车闪烁） |

**`dh`（空驶腿）只写 true，不写 false**（仓库惯例"有才写"）。**凡是带腿名的事件都得带它** ——
段占用、段等待、工序事件都算；只给一部分会让同一条腿出现自相矛盾的描述。

**版本闸门**：`TraceDoc.ingest` 读到 `version < 5` 直接 `push_error` 要求重新导出，
**不做静默降级**。每一版都是"老回放读新 trace **只错在画面上、不报错**"：
v2 之前缺 `step`/`frm`/`to`（行程方向画反）、v3 之前腿名带 `@空驶` 后缀
（空车画成载着梁）、v4 之前段事件缺 `mover`（一片梁被两辆车交替搬时后一辆的段整段丢失）、
**v5 之前缺 `load_placed`**（梁在哪儿只能从资源账本反推 —— 台车已占模板位、骨架还在胎架上时，
同一片梁会被画在三个地方）。

**腿名归并键必须带 `dh`**（`_build_mover_legs` / `_build_step_intervals`）：腿名已是裸步名，
`to_truck@空驶` 与 `to_truck` 现在同名，不带 `dh` 会把空驶腿和载运腿并成一条 ——
那条腿的 `from→to` 变成"停车位置→目的地"，移动体在回放里斜穿过去，"先去取件"那一折凭空消失。

**荷载归属**（`TraceDoc.load_carriers` / `load_carrier_at`）：由 `load_attached` / `load_detached`
**成对配区间**。后端 `_attach` 换载体时会**先补一条 detach**（龙门吊把梁从台车上吊起来那一刻，
台车就不载它了），所以每片梁的事件严格交替，直接配即可。

**荷载位置**（`TraceDoc.load_nodes` / `load_node_at`）：由 `load_placed`（工序陈述）与
`load_detached`（落点）**设**、`load_attached`（上了车）**清**。注意它与载体那套**口径不同**：
载体严格交替、成对配即可；位置是**覆盖式**的（`_mark_load_at` 直接盖掉 `Load.node`），
两次设之间可以没有清，所以来一次新设就把前一段**收口**。
`load_node_at` 返回空串 = "不在任何节点上"（在车上，或引擎还没说过），
**调用方要把空串当成"不知道"而不是"不在场"** —— `trace_viewer.gd` 的格位否决就靠这条。

- 龙门吊移动编码：move 步内 mover（cap-1）占全程，`ring:A-B` 段连续 acquire/release，`Δt = 边长/(speed*3600)`；腿名是**裸步名**，是不是空驶腿看 `dh` 字段（trace v3 起；v2 是步名带 `@空驶` 后缀）。

### 6.1A 实现说明（M4 已落地，与设计稿的差异）

实现集中在两个文件，绘制层用内层类写在 `trace_viewer.gd` 里（与编辑器同风格），
没有单独拆 `scene_builder.gd` / 各 sprite：

- `scripts/trace/trace_doc.gd`（`TraceDoc`）— 解析 + 全量索引。**两处必须全量预建**，
  增量重放做不到：
  - `step_intervals`（工序区间）：重放游标看不到未来的 `beam_step_end`，拿不到区间长度就没法画进度；
  - `mover_segs`（移动体逐段行程）：同理，"正在走的那一段"还没有 `occ_release`，
    拿不到 `t_out` 就无法内插，画面会卡在段起点。
  - 排序必须**稳定**：`Array.sort_custom` 在 Godot 里不稳定，同一时刻的
    `beam_step_start`/`beam_step_end` 会被打乱、配不成对 → 用下标做稳定排序。
- `scripts/trace/replay_controller.gd`（`ReplayController`）— 资源占用格（`slots`）、
  梁工序状态、`seek/play`、`mover_at/step_progress/current_step` 查询。段不占槽位。
- `scenes/viewer/trace_viewer.gd|.tscn` — UI + 三个绘制层（轨道/站点/移动体）+ 梁工序侧栏。

**节点名 → 坐标**：trace 里没有坐标，靠 `layout.json`：
`轨道节点名 → 站点 id → pos_px`；`_r` 折返节点剥掉后缀回到基站点。
**站点 id ≠ 工序资源键**（`f1f` ↔ `form`、`rtc1` ↔ `curing_shed`），
占用格靠 `StationDef.type` 做映射（与 `yard_layout.scenario_overrides` 一致）。

默认自动加载 `results/raceway_demo/trace.json` + `godot/samples/raceway_demo/layout.json`
（见 `samples/raceway_demo/README.md`），也可用工具栏按钮手动载入。

> 时间轴长度取 `max(meta.horizon_h, 最后一个事件的 t)`：`horizon_h` 是"完工口径"的时刻，
> 装车等事件可能在其之后（样例里 horizon=512h、末尾事件 960h），只用 horizon 会截掉尾巴。

### 6.1B 回放**直接按布局渲染** + 移动体沿物理轨道走线（M4 修订）

**背景**：第一版回放画的是 trace 里的**仿真拓扑**——`pallet_raceway` 是多条前进线与返回线**折叠成的一条环**
（`p1→f1f→p2→f2f→rtc2→rtc1`，其中 `f1f→p2`、`f2f→rtc2`、`rtc1→p1` 是跨线斜线）；
`gan_loop` 的 16 个节点里有 8 个 `_r` 折返节点与前半段**同坐标**，每条边被画两遍。
于是画面是一张网，和用户画的布局完全不像。

**现在的做法**：
- **底图直接用 `layout.json`**（零改造）：
  - `RailLayer` 按 `rails[]` 画直线轨道（与编辑器同一套画法：轨距双线 + 枕木 + 类型徽标 + 按 kind/role 着色）。
  - `StationLayer` 按 `stations[]` **全部**画出来，位置用 `RailPath.station_pos()` 派生、
    尺寸用 `StationNode.geom_size()`（与编辑器同一个换算，含 96×68 保底）、标签用**站点自己的 label**。
    （此前只有"出现在 trace 轨道节点里"的资源才画，`sto3/sto4`、`jigs` 直接看不见；
    标签也误用了工序资源名，4 个存梁台座全叫「存梁台位」。）
- **动态仍来自 trace**，只做一次映射：
  - 占用：站点 type → 工序资源键（`_res_keys_for_type`），同一资源的多个站点按顺序分配占用格
    （`storage` 容量 4 ↔ 4 个存梁台座 → 前 N 个点亮）。
  - 移动体：`RailPath.point_at(from, to, u, kind)` —— **沿物理轨道**定位。
- **`RailPath`**（`scripts/trace/rail_path.gd`）把布局的轨道建成平面图：
  顶点 = 轨道端点 + 挂轨站点位置 + 吊具横摆的落点（近者合并，横移轨就是靠端点重合把两条线接起来）；
  边 = 同一条轨道上相邻顶点之间的段 + 每个工位到龙门吊轨最近点的"吊具横摆"边。
  **分两张图**：台车只能走台车轨；龙门吊走龙门吊轨 + 吊具横摆。路径取**最短路径**
  （折叠环没有一致的物理方向，最短路径是唯一稳妥约定），结果一定落在轨道上。
- 设备带（张拉/压浆/浇筑/胎架/横移台车这些没有独立站点的资源）改为**跟着内容包围盒**放在场地下方，
  不再用固定 y 压住台车线。

> 注意：这只是**渲染层**的规避。根因（工序链无法绑定到每条线自己的节点 → 只能折叠成一条环）仍在
> `TODO.md §1`，要真解决需要"多线独立节点绑定"。

### 6.2 场景构建（原设计稿，实现时按 6.1A / 6.1B 落地）
- 站坐标：优先读配套 `layout.json` 的 `ring.order`+`pos_m`；否则按 edges 比例自动摆成封闭多边形（半径 = 总周长/2π，最小边 ≥ 60px）。
- `StationDraw`：站名块 + cap 个容量格，格内被占梁上梁色。
- 设备类资源（form/concrete_placer/tension_jack/grout_machine/rebar_crew/jigs/curing_shed 等非站资源）若无 layout 摆位，则停靠在场地下方设备面板（每资源一行 cap 格）。
- 轨道：闭合折线 + 当前被占段高亮。龙门吊：方块 + 名称，每帧从 ReplayController 取位。

### 6.3 回放控制器（`replay_controller.gd`）
状态（全 Dictionary，seek 可重置）：
- `_events`（排序后）、`_next_idx`（播放游标）
- `_slots: {res: [beam_id...]}`（acquire 落第一空格/release 置空；cap 越界防御）
- `_beam: {id: {step, step_start, step_end, produced, shipped}}`
- `_mover_segments: {mover: [{seg, t_in, t_out, a, b}]}`

API：
- `seek(h)`：重置后顺序重放 `t <= h` 全部事件（O(N)，万级事件无压力）。
- `play(dt, speed)`：切到 `h += dt*speed`，从游标增量应用 `t <= h` 的事件；到 horizon 自动暂停。
- `mover_arc_pos(mover, h)`：对段列表，命中 `[t_in, t_out)` 时按 `(h - t_in)/(t_out - t_in)` 在线性段 a→b 内插值（**恒沿 positions 正向**——与 `results/demo_ring/trace.json` 实测一致）；空闲停在最后到达点。
- 工序进度条：`(h - step_start) / (step_end - step_start)` 夹取 0..1。
- 空驶腿：**腿名没有后缀**（trace v3 起），看 `dh` 字段 —— 段事件/工序事件都带；
  `_step_cn(name, dh)` 显示成「装车·空驶」。空驶腿仅 mover 运动、荷载在取件点等待。

### 6.4 播放 UI（`TraceViewer.tscn`）
播放/暂停、倍速 OptionButton（0.5/1/2/4/8×）、`HSlider 0..horizon_h`（拖动 → `seek` 每帧）、时间标签（X h，换算第 N 天 = floor(h/24)）、载入 trace / 载入 layout、返回编辑按钮；状态栏显示梁数 / 事件数。

---

## 7. 数据类清单（`scripts/data/`）

均为 `RefCounted` + `class_name`，带 `to_dict()/from_dict()`（GDScript 无类型化 JSON，Dictionary 为接缝）：

| 类 | 字段 | 用途 |
|---|---|---|
| `ScenarioParams` | 镜像 `beamyard/config.py:ScenarioParams`：`name, rebar_stations, beds, form_sets, concrete_placers, tension_jacks, grout_machines, gantry_cranes, storage_capacity, truck_out, completion_event, dispatch, install_start, install_per_day, horizon, seed, replications, collect_detail, debug` + `extra_resources/resource_labels/resource_labels_short`（Dictionary） | 写 scenario.toml |
| `RouteStep` | `name, process_time(float|Array), acquire, hold, release(Array[String]), release_at, wait_until, wait_free, parallel(Array[String]), move(Dictionary)` | 写 [[routes]] |
| `TrackDef` | `kind, positions(Array[String]), edges(Dictionary "a-b"→float)` | 写 [tracks] |
| `MoverDef` | `track, start, speed` | 写 [movers] |
| `DemandRow` | `beam_type, qty, beam_id(""), release_time, due_h, install_h(float|null)` | 写 [[demand]] |
| `RunConfig` | 容器：`scenario,routes,parallel,tracks,movers,demand`；辅助 `segment_key/ring_forward_edges` | TOML 整体 |
| `StationDef` | `id,type,pos_px(Vector2),label,rail,offset_m,plan_w_m,plan_d_m,params`，派生 `pos_m`（**无 `capacity`**：一个站 = 一个单位） | 布局模型 |
| `YardLayout` | `name,scale_m_per_px,stations,ring_order,edges_m,movers,demand_rows,process_brief` | 布局模型 |
| `LayoutIO` | `save/load(path, layout)`，版本守卫 | layout.json 读写 |

容量键转换辅助在 `ScenarioParams.build_resource_capacities()`：复数键→资源键字典 + 叠加 `extra_resources`（对齐后端 `config.py:229-242`，键序=锁序）。

---

## 8. 验证与验收

| 阶段 | 验证方式 |
|---|---|
| M0 | 工程打开 0 报错；`godot --headless --script res://tests/test_m0_smoke.gd` 打印 `M0 SMOKE OK` |
| M1 | ① 重构出的 `process.toml` 与 `config/demo_ring/process.toml` 逐行一致（忽略注释）；② 兜底生成 → `python -m beamyard.main run --scenario/--process/--demand-file -r 1 --out <dir> --export-trace <trace>` **exit 0** 且 trace 生成 |
| M2 | 手动：摆站、设容量、生成环线、保存 layout.json、重载一致；相机平移/缩放/删除正常。自动化：`tests/test_auto_xfer.gd`（端头对齐/重复点击不堆叠/参数保留）、`tests/test_transfer.gd`（两模式换向 + 端头边 = 对接位移）；两模式夹具端到端后端 `run` exit 0 |
| M3 | 填 Key → 对话确定工艺 → 生成三段 TOML（staging）→ **试运行** exit 0 且 trace 生成；刻意让 AI 产一个坏配置 → 试运行报错 → **一键修复** → 再试运行通过；不满意可多轮修订直到用户确认 |
| M4 | 载入 `results/raceway_demo/trace.json`：移动体沿各自轨道段插值（段必须首尾相接、方向沿 `positions`），站点占用格随事件变化、工序进度条正确；`seek(t)` 与 `play` 到同一时刻状态一致。自动化：`tests/test_replay.gd`（纯逻辑）+ `tests/test_viewer.gd`（场景冒烟），样例见 `samples/raceway_demo/` |
| M5 | 运行完自动切动画；失败展示日志；中文渲染；1600×900；缺 python/key/网络友好提示 |

**通用门槛**：任何被存盘的生成配置，必须能通过后端 `python -m beamyard.main run ...` 解析运行（exit 0）才算通过。

---

## 9. 风险与对策

| 风险 | 对策 |
|---|---|
| TOML 精确性（最高） | M1 逐行对比测试；每次生成后后端 run 验收；`repr_*` 集中一处并单测 |
| Windows 无-shell OS.execute + cwd/导入 | Godot 4 的 `OS.execute` `working_directory` 参数 + `python -m beamyard.main`（已核实 main.py 支持 `--scenario/--process/--demand-file/--out/--export-trace/-r`） |
| 线程安全 | OS.execute 放 Thread，仅回写布尔/退出码；UI 轮询；输出经日志文件回读 |
| 中文渲染 | SystemFont 微软雅黑主题，不打包字体 |
| AI 改坏硬约束 | prompt 钉死 + 落盘 scanner 校验 + 后端运行时校验 |
| 模型/API 漂移 | schema 文档固化；默认 `claude-opus-4-8`；不发送已移除采样参数 |
| 大 trace 性能 | 解析+索引**一趟扫描**（已排序时跳过重排，见 `TraceDoc._build_indexes` / `_stable_sort_by_t`）；>4 MB 的 trace 走**后台线程**，主线程只建界面（`ReplayPanel.async_min_bytes`）；梁行分帧建（`BEAM_ROWS_PER_FRAME`）；seek O(N) 重放；`_draw()` 仅脏刷新。实测 29 万事件 / 900 梁：解析+索引 ~2.2 s（后台），点「施工回放」立即返回 |
| 对话上下文随轮次增长 | `history` 仅保留最近 N 轮（如 12 条）；system 恒定不受影响；长修订建议 AI 只输出变更段 + 完整 fenced（AI 输出完整三份即可，不强求 diff） |

---

## 10. 扩展点（非本期）
- 非环轨道（`kind` 扩展：直线/网格）、多轨道 + 多龙门吊（回放插值按轨道独立）；
- 布局级验证（前置检查：缺边/孤立站/龙门吊未挂环 → 生成前报错）；
- 更多梁型模板（T24 等）成套模板切换；
- AI 生成的 process 链差异预览（diff 高亮后再落盘）；
- 结果面板（报表/甘特图/利用率图内嵌加载）。

---

## 附录 A：后端关键引用（实现时对照）
- `beamyard/config.py` — `ScenarioParams`/`StepDef`/`TrackDef`/`MoverDef`/`RunConfig`；`_parse_*` 与 `_build_*_lines`；`build_resource_capacities`（复数→单数锁序）；`full_capacity_registry`。
  **StepDef（2026-09 新增）**：`release_bound` / `release_slot` 两个布尔字段；
  `move` 字典允许键 `{mover, to, to_bound, from, from_bound, bind, occupy}`，其中 `to`/`from`
  可以是位置名**或位置名数组**（数组 = 候选位，运行时挑）。
  **目标位 `to` 与 `to_bound` 恰好给一个**（后者见下）；`to_bound` 与 `bind` 互斥。
  `at = '<节点名>'`：本步开始时把**荷载**放到这个节点上（`TODO.md` 第 13.11 条）。
  值必须是某条轨道上的节点 —— 建引擎时静态校验（`_validate_load_marks`），
  与 `_load_pickup` 的运行时闸门同一个口径。位置**持续有效**到下一次搬运改写它；
  与 `move`/`parallel`/`wait_free` 互斥；**不产生荷载事件**（那是"换载体"专用）。
- `beamyard/model.py` — `_exec_move` / `_exec_step` / `_beam_flow`。
  **多线独立节点绑定（2026-09 新增）**：
  - 每梁一份 `bound: dict[str, object]`（运行时绑定的实体 → request 句柄）。
    **故意不进 `held`** —— `held` 的键参与"只向更高锁序请求"的运行时断言，
    而移动体/池/存梁位都是锁序最靠后的，放进去会把后面所有 acquire 都卡死；
    独占性由 simpy 资源本身保证。
  - `move.bind=true`（mover 须是池名）：登车时派工选一台并记进 `bound`（连同池槽），
    本梁后续 move 直接复用，不再重新派工；
  - `move.to` / `move.from` 为数组时：静态校验放宽为"每台车在**自己的轨道上**至少有一个候选"
    （`_check_mover_move`），运行时 `_pickup_node` / 目标挑选也只在**本车轨道**的候选里选 ——
    这一条就是"多线各自成环、一台台座只走自己那条线"的实现；
  - `move.occupy=true`：到站占用与目标节点**同名**的 cap-1 资源（存梁位按位注册成独立资源）；
  - `move.from_bound=true`：取件点 = **荷载此刻在哪**（`_load_pickup`，查 `Load`）。
    荷载在载体上就取载体的实时位置（`_mover_pos`），否则取它停着的节点。
    **这是查表，不是反推** —— 第 13 条之前这里是 `_beam_location()`：扫 `bound`/`held`
    找"有位置的载体"现算，规则和 SimPy 那本账各自演化、没人负责对齐，
    「装车没有吊运动作」那个 bug（`TODO.md` 第 11 条）就死在这条缝里。
    只剩一道闸门：解出来的节点必须在本移动体的轨道上，**够不着直接报错、不静默退回
    "从当前位置出发"**（静默做错事正是那个 bug 藏了几百小时的原因）；
  - **荷载（`Load`，2026-09 新增）**：`_loads: dict[beam_id, Load]` —— 引擎里继
    `_mover_pos` 之后的**第二份显式状态**（"被搬的东西在哪、被谁载着"）。
    写入口只有**三处**：`_attach` / `_detach`（搬运的结果）、`_mark_load_at`
    （工序的陈述，即 `StepDef.at`；在载体上时要么什么都不做、要么报错，绝不两处同时有值）。
    `_mark_load_at` 在 `_exec_step` 里**排在 acquire 之后**（"开工了"才算数，排队不算），
    时刻取 `env.now`。位置**只存一份**（在载体上时 `node` 为 None，读载体）。
    `Load` 是占用账本的**投影、不仲裁** —— 谁拿到车仍只由 cap-1 资源说了算。
    换载体时 `_attach` 会先补一条 `detach`（龙门吊把梁从台车上吊起那一刻），
    使每片梁的事件**严格交替**。产出 `LoadEvent` → trace 的
    `load_attached` / `load_detached` / `load_placed`（回放据此不必再解析腿名里的 `@空驶`、
    也不必从资源账本反推"梁在哪儿"）。
    不变量见 `tests/test_load.py`。详见 `TODO.md` 第 13 条；
  - `move.to_bound=true`：目标位 = **本梁 `bound` 里那台移动体**此刻所在的节点
    （运行时才解得出，静态 `_check_mover_move` 全跳过，改由 `_exec_move` 里的
    **运行时轨道闸门**兜底，口径与 `_load_pickup` 一致）。
    注意它去的是**绑定的那台车**，不是本步的 `mover` —— 吊运步里前者是台车、后者是龙门吊。
    检修时先看这条：**解出的节点必须真的在本移动体的轨道上**；
  - ④' 的**到站补挂**判据是 `keep_mover and load_place(ld.id) == to`：
    "车确实停在了荷载所在的那个节点上"才算接上了货。少了后半句，台车开到模板位时
    会把**还压在胎架上**的骨架记成已上车，之后 `load_place` 跟着台车漂走；
  - 段事件报 `mover`（哪台车在走这一段）：回放不再按"梁此刻占着谁"反推归属 ——
    一片梁可以同时占着绑定的台车与来吊运的龙门吊，反推会丢段（`TODO.md` 第 13.11 条）；
  - `StepDef.release_bound` / `release_slot`：在**任何 acquire 之前**分别释放绑定的移动体 /
    占用的目标位资源（时机通常不同：卸梁放台座、架梁放行才腾存梁位）；
  - `_beam_flow` 末尾兜底释放未还的绑定，避免监控里留下永不闭合的占用。
- `beamyard/data.py` — `BeamItem`/`BeamDemand`（demand 字段）。
- `beamyard/trace.py` — `build_trace`/`_meta`/`_events`，`_EVENT_ORDER` 稳定序，未闭合 occ 以 makespan 补终点。
- `beamyard/main.py` — `build_parser`（run 子命令 flags）、`_load_base`（自动发现 `config/{scenario,process,demand}.toml`）。
- `beamyard/monitor.py` — `StepRecord/OccRecord/WaitRecord`（事件数据来源）。
- `beamyard/viz.py` — `frame_state()`（可参考的纯时间回放函数）。
- 示例数据：`config/demo_ring/{scenario,process,demand}.toml`、`results/demo_ring/trace.json`（gitignored，磁盘上有）。

## 附录 B：验证命令速查
```bash
# 后端跑一次并导出（Windows PowerShell）
python -m beamyard.main run --scenario config/<name>/scenario.toml --process config/<name>/process.toml --demand-file config/<name>/demand.toml -r 1 --out results/<name> --export-trace results/<name>/trace.json

# Godot headless 测试 —— **就下面这一段，没有"另外还要跑一个"**
cd godot
for f in tests/test_*.gd; do
  godot --headless --path "$PWD" --script "res://$f" >/dev/null 2>&1 \
    && echo "OK   $f" || echo "FAIL $f"
done
```

每个 `tests/test_*.gd` 都是**各自独立的 SceneTree 脚本**，逐个跑，各自打印 `XXX OK` /
`XXX FAIL` 并以 0/1 退出（提交信息里的"Godot 32/32"指的就是它们）。

> ⚠ **从前这里有个坑，已经填了（2026-09-20）**：`tests/test_m0_smoke.gd` 当时叫
> `runner.gd`，**不带 `test_` 前缀**，于是上面这个循环盖不到它 —— 结果它里面有一条断言
> **红了两天没人发现**。改名不是洁癖，是修这个洞。
> **规矩：新加测试一律叫 `tests/test_*.gd`**，否则它不会被人跑到；
> 一条没人跑的断言，等于没写。

注意 `tests/test_viewer.gd` 读 `res://../results/raceway_demo/trace.json` —— **磁盘上没有
就打印 `VIEWER SKIP` 并以 0 退出**（看着像通过，其实什么都没跑）。所以前端测试前先跑一次
后端导出（上面的命令）。另外这类脚本解析失败时会**挂死而不是退出**（见 `TODO.md` 第 8 条），
批量跑时给个超时兜底。

---

## 附录 C：GDScript 告警闸门

**背景**：GDScript 的解析告警（`UNUSED_PARAMETER` 之类）**只在编辑器里出**。headless 下
三种最自然的查法 —— 运行时 `load()` 全项目脚本、`--check-only`、批量跑 `tests/test_*.gd`
—— **一条都不打印**。所以测试套件对告警是全瞎的，它们只会静静攒着：2026-09-20 一次清点出
**43 处**，攒了不知道多久没人发现。形状和附录 B 那个 `runner.gd` 的坑一模一样：
**够不着的检查等于没检查**。

**闸门**：`python -m pytest tests/test_gdscript_warnings.py` —— 跟着 pytest 一起跑，
不需要单独记。两个部件：

| 文件 | 干什么 |
|---|---|
| `godot/tests/warn_probe.gd` | 逐个 `load()` 全项目 `.gd`，另打印 `WARNSET` 行报告各告警档位 |
| `tests/test_gdscript_warnings.py` | 问引擎该提哪些 → 写 `godot/override.cfg` 把它们提到"错误"级 → 跑探针 → 断言零告警 |

**为什么用 `override.cfg` 而不是改 `project.godot`**：告警档位在**引擎启动时**就读定了，
运行时 `ProjectSettings.set_setting()` 改不动它 —— 必须落成文件。`override.cfg` 是新文件、
Godot 会在 `project.godot` 之上叠加它，**不碰用户的项目设置**：万一进程被打断，最坏只留一个
可删的临时文件（已进 `.gitignore`）。正常跑完 `finally` 会删掉。

**两条设计约束**（都是本仓库的老规矩）：

- **提哪些告警是问引擎的，不写死名单** —— Godot 将来加一类默认"警告"级的新告警，闸门自动跟上；
- **拿到"零告警"之前，先证明提级真的生效了** —— 否则 `override.cfg` 一旦没被读进去就是**假绿**。
  这条自检本身就是这个仓库最恨的那类失败的解药。

**找不到 Godot 会 `skip`**（别人的机器上未必装了）：设 `GODOT_BIN` 指向可执行文件即可。

**处理办法**（`res://tests` 由 `project.godot` 的 `directory_rules` 静音，闸门只管生产代码）：

| 告警 | 怎么改 |
|---|---|
| `unused_parameter` / `unused_variable` | 名字前加 `_`，或**直接删掉** —— 死参数迟早误导人 |
| `shadowed_variable*`（撞 `Node.name` / `Node2D.scale`） | 改名。**别加 `_`**：那不是"没人用"，是"撞名"，改完顺手确认没读错 `self.xxx` |
| `integer_division` | 写成显式的 `/ 1000.0`，并确认截断确实是你想要的 |
| `unused_signal` | **先查是不是死线**：那批里 `pick_requested` 声明后 connect 了 3 次、却从没 `emit` 过，整条是死的 |
| 名字被外部契约钉死的 | 只能 `@warning_ignore("...")`，**并在注释里写明为什么** |

> 反例（**唯一保留的 `@warning_ignore`**）：`scenario_params.gd` 的 `seed`。它就是 TOML 键名，
> `tests/test_frontend_field_parity.py` 钉着"GDScript 顶层 `var` 名 == 后端字段名"——
> 改成 `rng_seed` 当场把跨端闸门掀红（试过）。这种名字动不得，只能就地静音。

> 2026-09-20 那次整理：43 处 → 0。生产代码 28 处逐条修，其中三处是真东西 ——
> `pick_requested` 死线（连同 3 处 connect 和 handler 一起删）、`workbench.gd` 一个死变量、
> `config_fallback.gd` 6 个死参数；`res://tests` 15 处按目录静音。
---

## 附录 D：界面该静态还是动态（2026-09-21 定）

**判据是一条，不是"多复杂"**：

> **这个控件的「结构」在设计时知不知道？**
>
> | | 例 | 放哪 |
> |---|---|---|
> | 知道（几个标签、几个输入框、怎么排） | 面板、对话框、表单 | **`.tscn`** —— 文案/数值/条目运行时填 |
> | 不知道（几条、几列由数据决定） | 梁行、需求行、资源分组、设备带 | **代码**，但**一行长什么样若固定，把那一行做成 `.tscn` 再实例化** |

**这不是性能问题。** 当初划"UI 全部代码构建"那条线，理由写的是
**"避免手写复杂 `.tscn`"**（`workbench.gd` 头注释原文）—— 是**书写成本**，不是运行时开销。
（真论开销，`instantiate()` 一个 `.tscn` 跟 `ClassName.new()` 加一串 `add_child()` 是一回事。）

**代价是"看不见"**：代码搭的界面在 Godot 编辑器里**根本不存在** ——
想调个间距只能改代码再跑一遍，而且**版面坏了没人看得出来**。实测两次：

| 什么时候 | 坏成什么样 |
|---|---|
| 2026-09-20 | 工作台全部面板都在代码里 → 用户打开编辑器**看不到任何面板** |
| 2026-09-21 | `NewProjectDialog` 是代码搭的 → 对话框被撑到 **620×2060**、**确定键跑到 y=2022（窗口外）** |

两次都是**用户手动跑起来才发现的**。第二次的病根是 `Label.autowrap_mode` 那条老坑：
**在拿到真实宽度之前**，Godot 按"一行一个字符"折行算最小高度，一句提示就能把最小高度
顶穿窗口。**每个自动折行的 Label 都要给一个确定的宽度**（同一个坑，
`workbench.gd::_inspector_min_width()` 早就记着）。

### 四条硬规矩

1. **接线一律走 `%名`**（`unique_name_in_owner`），**不用 `$A/B/C` 路径** ——
   让"版面重排"与"代码接线"互不牵连。反过来：**删掉 `.tscn` 里某个勾 = 代码里当场取到 null**，
   改名同理，两者都没有编译期提示。
2. **`.tscn` 里写不住注释。** Godot 保存场景时是**从资源数据重新序列化**的，`;` 注释不属于资源。
   所以**"为什么"一律写在 `.gd` 里**，那边只放结构。
3. **从场景实例化，不许裸 `.new()`** —— 控件树在 `.tscn` 里，裸 `.new()` 拿到的是一个
   **没有子节点**的空壳，`@onready` 的 `%名` 全部取空、界面一片空白，**而不报任何错**。
   （`AiPanel` 踩过一次；`Workbench._ensure_project()` 那条注释也写着。）
4. **配色与字号不进 `.tscn`** —— 从 `UiStyle` 给。抄一份进场景，"一处定义、处处引用"当场作废。

### 闸门

`tests/test_dialogs.gd` 扫 `scenes/**/*.gd` 的源码，**`ConfirmationDialog.new()` /
`AcceptDialog.new()` 必须归零** —— 对话框要么有 `.tscn`，要么走
`ConfirmDialog`（全仓库唯一的通用确认框）。

**`FileDialog` 有意不在闸门里**：它是引擎原生的，我们只设过滤器与模式，
**没有任何"版面"可调** —— 给它做 `.tscn` 只是把两行配置挪个地方。

**为什么是闸门而不是"记住"**：附录 B 记着那个教训 ——
`runner.gd` 不带 `test_` 前缀，于是循环盖不到它，**一条断言红了两天没人发现**。
够不着的检查等于没检查；这条规则也一样，写进文档只是"提醒"。
