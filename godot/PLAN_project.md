# 项目文件夹：布局 / 配置 / 回放产物合一（2026-09-21）

> **文档状态（2026-11-22 标注）：✅ 三轮已完成（切片 0–4），本文转为历史设计与实施记录。**
> 仍有一个**可选**项未做：切片 5「旧 `results/` 的显式迁移路」。
> 当前"还有什么没做"以 `TODO.md` 为准；下面的回归基线保留**当时**的数字供追溯
> （当时 39/39、pytest 228；当前 47/47、pytest 234）。文档索引见 `godot/PLANS.md`。

> **这份文档是为了跨对话断点续做**（跟 `PLAN_ui.md` / `PLAN_m3.md` 一个用途）。
> 进度表在下面，做完一格划一格。下面"为什么"那些段落是**决策依据**，
> 动手之前先读 —— 里面几条是踩过才写下的。

---

## 进度

| 切片 | 内容 | 状态 |
|---|---|---|
| 0 | `paths.gd` 加项目路径纯函数 + `tests/test_project.gd` | ✅ |
| 1 | 项目轴 + 建项目 + 自动保存 + 顶栏收口（**合并了原计划的 1/2/3**，理由见下） | ✅ |
| 2 | 回放绑定当前项目 + `tests/test_replay_project.gd` | ✅ |
| 3 | 试运行产物落 `runs/<戳>/` + `tests/test_run_history.gd` | ✅ |
| 4 | 收尾：`.gitignore` / `DEVELOPMENT.md` / 本文档 | ✅ |
| 5 | **（可选，未做）** 旧 `results/<名>/trace.json` 的显式迁移路 | ⬜ |

**回归基线**：Godot 39/39（原 33 + 6 个新测试）、pytest 228 passed。

---

## 起因

用户报的（2026-09-20）：

> 打开先进入空白画布。此时可以拖拽资源，ai 对话是用不了的，为什么回放可以？
> 还有现在的布局文件、配置文件和回放文件是分散存放的？应该作为一个项目一起存放吧？

两句其实是**同一个病根**：

| | 输入是什么 | 结果 |
|---|---|---|
| AI 模式 | **当前内存里的布局** | 空场地 → 灰着（有意拦的） |
| 回放模式 | **磁盘上任意一份 trace** | 别人的历史产物躺在全局 `results/` 里 → **亮着** |

也就是说：**回放能用，不是因为这份项目有东西，而是因为全局目录里恰好有东西。**

再往下挖就是文件分散：

| 产物 | 旧位置 | 由谁决定 |
|---|---|---|
| `layout.json` | 任意（默认 `config/<名>/`） | 用户点 FileDialog |
| 三份 TOML + `generated.json` | `config/<名>/` | `layout.name` → `scenario_name`，回退 `"workbench"` |
| 试运行暂存 | `results/<名>/stage/` | 同上 |
| `trace.json` + `report.txt` | `results/<名>/` | 同上 |

三者只靠一个字符串 `layout.name` 维系，而它**界面上根本没有编辑入口** ——
`config/my_yard/` 就是这么冒出来的（点一次「保存布局」，磁盘上悄悄多一个目录）。

---

## 做成了什么

### 一个项目 = 一个文件夹

```
des/projects/<项目名>/              ← 默认位置，保存时可另选
  project.json                      ← **哨兵** + 元数据 {version, name, created}
  layout.json                       ← 当前布局（自动保存写这一份）
  scenario.toml  process.toml  demand.toml  generated.json
  generated_layout.json             ← 落盘那份配置对应的场地存档
  runs/<戳>/trace.json + report.txt + layout.json
  stage/                            ← AI 拼装的暂存
  process.toml.bak-<戳>             ← .bak 落在被覆盖的文件旁边
```

`.gitignore` 里有 `projects/` —— 那是用户数据。

### 工作流

1. 打开 → 空白画布，**只能拖拽**；
2. **拖下第一个资源** → 弹一次「给项目起名 + 选位置」，这就是建项目；
   取消 = 这次落点不做，顶栏常驻「还没有项目」；
3. 之后**每次改动自动写盘**（顶栏显示「已保存」）；
4. 三个模式各自的前置条件都是**项目**：空项目下 AI 与回放**都是灰的**，
   且理由各说各的（"没有项目" vs "这个项目还没跑过试运行"）。

---

## 三条承重的设计决定（**改之前先读**）

### ① 哨兵是 `project.json`，不是 `layout.json`

`layout.json` 是用户能任意载入的**通用格式**（`_do_load()` 收任意 `*.json`）。
拿它当哨兵 = 把 `godot/tests/fixtures/` 也判成项目 → **自动保存会当场改写那边的基准**，
且**不报任何错**（测试基准被自己的功能吃掉，肉眼看不出来）。

判据收成**一处**：`Paths.is_project(dir)`。**不许任何人自己拼 `layout.json` 去判** ——
那就是"引擎知道的事实别让消费方再反推"（`TODO.md` 第 13 条）在路径上的第一个违例。

`is_project` 与 `read_project` **分工**（别合成一件事）：

- 哨兵**在** → 地盘是项目的（**读不出来也一样**，自动保存不许当普通目录往里写）；
- 哨兵**能读** → 才谈得上"打开"。

**硬规矩**：自动保存只写 `is_project()` 为真的目录（牙在 `test_project_save.gd`）。

### ② 自动保存不加 touch 点

`_saved_fingerprint` 那句注释早就论证过"**指纹要算出来、不能记出来**"——
**那条论证对写盘同样成立**：改 `_layout` 的地方十几处，记出来的话漏一处就是静默丢改动。

所以挂载点是 `_process()` 里的 `_autosave_tick()`（**全文件唯一"每帧都跑、不受模式影响"**的地方），
每 0.5 秒算一次指纹，变了就写。三个约束：

- 手势中不写（`_gesture_in_flight()`，与 `_clear_inflight_gestures()` 共用名单）；
- 没项目不写（这也是**测试确定性**的来源：十几个直接实例化 `Workbench.tscn` 的测试天然不写盘）；
- 写失败记 `_auto_err` + 记下失败的指纹（同一版本别每 0.5 秒重试），顶栏**常驻**显示。

### ③ 回放只认当前项目

`_latest_trace()` 的**第 ③ 级兜底**（"`results/` 里最新的一个目录"）和
`replay_panel._refresh_picker()` 里那份**同样的扫描**一起删了 ——
同一件事有两个副本，正是会被反推导致的过期。

`_load_trace_abs()` 的**配对规则**也只剩一条：读 trace **旁边**那份 `layout.json`。
"退回同名落盘配置 `config/<名>/`"那条回退删了 —— 目录名与项目名本来就可以不一样
（项目能另存到任意路径），猜中了画对、猜不中画错，**而且不报错**。
缺那份副本时**明说残缺**，不许猜。

---

## 实施时偏离原计划的地方（记下来，免得下次重新踩）

1. **原计划的切片 1/2/3 合并成了一个。** 单独引入 `project_root` 而项目还无法创建时，
   `_ensure_session()` 会对每份布局返回 null，而 `can_enter_mode(AI)` 仍说 OK ——
   **测试全绿但功能是死的**（`TODO.md` §16 那种假绿灯）。

2. **`can_enter_mode(AI)` 加了"要有项目"**（原计划说这条是多余的）。
   原以为"空场地拦在前面，而空场地不能有项目" —— **实测不成立**：
   `_apply_layout()` 能造出"布局非空、却没有项目"的状态（测试直接调它）。
   与其让控制台喊 `push_error`，不如跟另外两件前置条件一样：**按钮是灰的、悬停说清**。

3. ~~**`NewProjectDialog` 是代码搭的，没有 `.tscn`**~~ —— **这条是错的，当天就被用户推翻并改掉了**。

   我当时的理由是"照它的兄弟 `SettingsDialog` 走"，还担心手改 `.tscn` 要造 `unique_id`。
   两条都站不住：
   ① 仓库早就定过这条线（`PLAN_ui.md`）：**几何在 `.tscn`、配色在 `UiStyle`、
   数据驱动的留在代码** —— 一个 6 个控件的面板没有理由破例；
   ② `unique_id` **是可选字段**（`AiPanel.tscn` / `ReplayTimeline.tscn` 一个都没有）。

   **代价当场就现了**：代码搭的界面在编辑器里看不见，所以没人发现
   **对话框被撑到 620×2060、确定键跑到了 y=2022（窗口外）** —— 用户手动测出来的。
   病根是 `Label.autowrap_mode` 那条老坑：**在拿到真实宽度之前，Godot 按"一行一个字符"
   折行算最小高度**，一句提示就能把最小高度顶穿窗口。修法是给每个自动折行的 Label
   一个**确定的宽度**（`.tscn` 里那两个 `custom_minimum_size = (560, 0)`）——
   同一个坑在 `workbench.gd::_inspector_min_width()` 那里早就记着。

   现在：控件树在 `NewProjectDialog.tscn`，脚本只接线 + 逻辑，接线一律走 `%名`。
   **`Workbench._ensure_project()` 必须 `NEW_PROJECT_SCENE.instantiate()`**，
   不能 `NewProjectDialog.new()` —— 裸 `.new()` 拿到的是没有子节点的空对话框。

4. **`save_to()` 的布局副本改名 `generated_layout.json`**（原计划没提）。
   落盘目标现在是**项目根**，而那里的 `layout.json` 正是**自动保存写的那一份** ——
   同名的话落盘刚拷完就被覆盖，**且不报任何错**。

5. **`AppState.last_run_dir` 没做。** 原计划要加这个字段，实际改成每次现扫
   `runs/` 里最新的戳 —— 少一份需要三处同步的状态，而且不可能过期。

6. **`_apply_project()` 里加了 `_apply_mode_buttons()`。** 换项目会改变"哪些模式进得去"，
   不重算的话按钮灰态是旧的 —— 点下去才被拒，而那正是这套灰态要消灭的东西。

7. **测试多了一个夹具 `tests/proj_fixture.gd`。** 六个碰布局的测试都要"先摆出项目前提"
   （模态弹窗在 headless 里没人点），抄六遍不如收成一处。
   **它刻意不带 `test_` 前缀** —— 它不是一条测试，进批量循环会挂住
   （而带断言的测试**必须**带前缀，否则不被人跑到）。

8. **`m3_chat.gd` 的工作目录改成了项目根**（原计划说不动它）。
   它的 cfg 里有 `out_dir`，而那个键已经没了 —— 不动的话试运行会失败。
   默认也从 `config/<名>` 挪到 `results/<名>`：前者是**入库目录**，而这里会写 `runs/` 与哨兵。

---

## 还欠着的

- **旧 `results/<名>/trace.json` 看不到了**（需求明确要的：回放只认当前项目）。
  显式迁移路**没做**：`_do_load()` 认领旧目录时若发现同目录有 `trace.json`，
  拷进新项目的 `runs/imported-<戳>/` 并 toast 说清。
  **不静默降级** —— 旧数据要么被显式搬过来，要么用户明确知道它不在了。
- **`config/my_yard/` 没删。** 原计划说"顺手删掉（旧'悄悄占目录'的化石）"，
  但实际那份是一份**真的 8 站场地布局**（2 轨 + 8 站 + 一行需求，9月18 写的），
  不是空目录。它未入库、删了不可逆 —— **留给用户定**。
- ~~**`AppState.layout_path` 是死字段**（全仓库只写不读）。~~ —— ✅ **2026-11 清理时已删除**（`set_layout()` 不再收路径；`_apply_layout()` 的第二参数标记为废弃）。
- **`config/raceway_demo/layout.json` 里那两处旧口径容量**（`rebar: 2`、`jigs: 2`）
  载入时会弹告警 —— `TODO.md` 第 15 条就记着，仍未处理。

---

## 验收命令

```bash
cd godot
for f in tests/test_*.gd; do
  godot --headless --path "$PWD" --script "res://$f" >/dev/null 2>&1 \
    && echo "OK   $f" || echo "FAIL $f"
done
```
外加仓库根 `python -m pytest tests/`（**passed 数一个不掉** —— 掉了就说明 `config/` 被碰过）。

逐条的牙：

| 断言 | 在哪 |
|---|---|
| 只有 `layout.json` 的目录**不算项目** | `test_project.gd` ★ |
| 坏哨兵：地盘是项目的、但读不出来 | `test_project.gd` |
| `stamp()` 字典序 = 时间序 | `test_project.gd` / `test_run_history.gd` |
| 没有项目时落资源 → **不落** + 弹窗 | `test_project_dialog.gd` |
| 取消 → 不落 + 磁盘上什么都没建 | `test_project_dialog.gd` |
| 第二次落资源**不再弹** | `test_project_dialog.gd` |
| 磁盘那份与内存那份**逐个 id 相同** | `test_project_dialog.gd` |
| **不许往不是项目的目录里写** | `test_project_save.gd` ★ |
| 0.4 秒不写、0.5 秒才写（不是每帧） | `test_project_save.gd` |
| 拖动中不写、松手后写 | `test_project_save.gd` |
| 没项目 → 理由说"没有项目"、**不说**"试运行" | `test_replay_project.gd` |
| **删掉 trace → 又变假**（反向对照） | `test_replay_project.gd` ★ |
| 项目 B 只看到 B 的 run | `test_replay_project.gd` |
| 「打开项目」认领一个已有的项目（不弹窗、不建目录） | `test_project_dialog.gd` |
| **哨兵读不出来的项目打不开** | `test_project_dialog.gd` |
| 每个对话框都能从 `.tscn` 起来、控件真的接上 | `test_dialogs.gd` |
| **`scenes/` 里不许再出现 `ConfirmationDialog.new()`**（闸门） | `test_dialogs.gd` |
| 每份 run 里都有 `layout.json` 与 `report.txt` | `test_generate_session.gd` |
| 布局副本叫 `generated_layout.json` | `test_generate_session.gd` |

★ = 少了它，一个明显错误的实现也能全绿。

### 那条断言当场抓到的真 bug（2026-09-21）

`_open_project_root()` 原来**只看 `is_project()`**（哨兵在不在），没看 `read_project()`
（能不能读出来）—— 于是 **version 认不出的项目会被"打开"成一个没有名字的项目**，
`AppState.project_root` 一落上，**自动保存立刻开始往里写**。
用户看到的是"我打开自己的项目，它怎么是空的"，然后就真的被覆盖成空的了。

这正是 `is_project` / `read_project` **分工**那条设计的用处：写的时候分开，
**读的时候忘了分开**。断言在 `test_project_dialog.gd::_check_open_existing_project()` 的末尾。


---

# 第二轮：项目 / 方案 两层（2026-09-21）

## 起因

用户定的模型：

> 布局+配置+回放 是**一组捆绑的**。一个项目中可以有多个这样捆绑的组。
> 打开某个布局，就会打开对应的配置和回放。想要切换，就得退出去重新选择一个布局
> 或者新建一个布局。界面一打开，先让创建项目或打开项目。

**关键事实**：今天 `<项目根>/` 的样子（`layout.json` + 三份 TOML + `generated.json`
+ `runs/` + `stage/`）**已经就是**用户说的那个捆绑组。所以这次是**整体下移一层 + 换个名字**，
不是重新设计 —— 自动保存 / AI 会话 / 回放 / `runs/` 相对"方案根"工作，**一处没改**。

用户随后推翻了本文档早先的一个说法，并推出了一个更根本的洞：

- ~~"项目级需求会让『同一项目下两条线做不同梁型』表达不了"~~ —— **我错了**。
  `config/demand.toml` 里 B32 与 T24 交替列了 15+15，`process.toml` 里
  `[[routes.B32]]` / `[[routes.T24]]` 各走各的链。**一份需求列多种梁型今天就能表达**。
- **"为什么需求会放在 `layout.json` 中？"** —— 问到点子上。`YardLayout.demand`
  住在 layout 里**没有设计理由**，只因为"编辑器是唯一的编辑面"。
  领域上制梁计划是**工程**的属性，换个布置不该换需求。
- **"当前界面中没有任何能够输入需求的地方"** —— 控件**在**（右栏第二个页签
  「需求与工艺」，`workbench.gd:_rebuild_demand_ui`），但每行是 **5 个没有表头的裸数字框**、
  空场地时整块空白、默认停在「属性」页签。**"有个控件" ≠ "找得到、看得懂"**。

## 进度

| 切片 | 内容 | 状态 |
|---|---|---|
| 1 | 目录两层 + 哨兵分家（`project.json` / `scheme.json`） | ✅ |
| 2 | 需求升到项目级 + 需求 UI 修好 | ✅ |
| 3 | 选择页（项目 / 方案）+ 导航 | ✅ |
| 4 | 跨方案对比（含后端 `save_results` 的裸 `NaN`） | ✅ |

## 切片 1 记录（2026-09-21）

**目录**：
```
<项目>/               project.json（哨兵）+ demand.toml（切片 2 用）
  <方案 A>/           scheme.json（哨兵）+ layout.json + 三份 TOML + runs/ + stage/
  <方案 B>/
```

**做了**：
- `paths.gd`：两个哨兵分家（**故意不同名** —— 同名会让 `is_project()` 读不出指哪一层，
  而那种错不报错）；`is_project`/`is_scheme`、`read_*`/`write_*`、`project_dir` /
  `scheme_dir` / `list_schemes` / `looks_like_legacy_project` / `demand_file`（留给切片 2）；
  两层哨兵的读写收成共用的 `_read_sentinel` / `_write_sentinel`（那几条契约必须两层一致）。
- `app_state.gd`：**`project_root` → `scheme_root`、`project_name` → `scheme_name`**，
  新增 `project_dir` + `project_name`（工程那一层）。
- `workbench.gd`：`_apply_project` → `_apply_scheme`（语义不变）；
  新增 `_open_project(project, scheme)`；`_open_project_dir()` 取代 `_open_project_root()`；
  `_migrate_legacy()`；`_on_new_project` 建**项目 + 方案1**；顶栏显示 `项目 / 方案`。

**两处偏离原计划，都写在这儿**：

1. **改名了 `AppState.project_root` → `scheme_root`**（原计划说"40 处引用一处不改"）。
   保持 `project_root` = 方案根、同时新增 `project_dir` = 工程根，会**永久**读不清
   —— 而仓库为同一个理由改过 `_set_mode` → `_set_tool`（`workbench.gd:937-941` 记着）。
   改名是一次 `sed`，靠测试全绿兜底。
2. **"39 个测试一行不改全绿"做不到**（原计划这么写）。断言**目录形状**的那几个测试
   必须跟着改 —— 因为形状正是被测的东西；夹具也必须改成建两层。实际动了 5 个测试文件。
   **没有任何行为回归**：改完 40/40 + pytest 228 全绿。

**旧结构迁移**：拆分之前，一个"项目"就是那个捆绑组（布局直接躺在项目根下）。
`_open_project_dir()` 认出来之后**问一句**（`ConfirmDialog`）要不要把它收进一个叫「方案1」
的方案里 —— **不许自己动手**：它在用户的目录里搬一批文件，而他只是点了一下"打开"。
搬完才写方案哨兵（反过来的话，崩在中间会留下"有哨兵、没内容"的空方案）。
牙在 `test_project_dialog.gd` 的 ⑤（断言**没确认之前一个字节都没动**）。

**还欠着的（切片 3 接手）**：
- `_open_project_dir()` 目前**取第一个方案**，多个方案之间没有界面可选。
- 「新建空项目」现在只是把两层都清空，**不问名字** —— 那归选择页。
- 项目名与方案名目前都不可改。

**新增测试**：`tests/test_paths_two_levels.gd`（两个哨兵不许互相冒充 / `list_schemes`
只列真方案 / 旧结构探得出来 / **新结构不许被当成旧结构**）。
验过有牙：把两个哨兵改成同名，当场报 6 条。


## 切片 2 记录（2026-09-21）

**存储**：`<项目>/demand.json`（编辑态权威，JSON）+ `demand.toml`（生成物，前端只写不读）。

**为什么是 JSON 而不是 TOML** —— 这是本切片唯一一处要交代的取舍：

> **"前端能写不就行了，为啥要读取？"**
>
> 读是必须的，**但读的不是那份 TOML**：打开一个项目时，右栏那一栏得把上次写的需求
> **显示出来给你改** —— 那一刻数据必须从磁盘回到内存。而前端**能读**的只有 JSON
> （`layout.json` / `project.json` 都是）：`parse_gate.gd:87` 写死了"前端没有 TOML reader"。
>
> 所以分工跟全仓库其余部分一字不差：**编辑态存 JSON，生成器产 TOML**。
> `demand.toml` 对前端**只写不读**，跟 `scenario.toml` / `process.toml` 一个待遇。

**做了**：
- `DemandPlan`（`scripts/data/demand_plan.gd`）：项目的制梁计划。
- `YardLayout.demand` **退场** → `legacy_demand`（只读老文件）+ 一条 `load_warnings`
  告警（"需求没丢，打开项目时会问你要不要并过去"）。`to_dict()` **不再写 demand**。
- `ConfigFallback.build(layout, plan, overrides)` / `PromptBuilder.layout_constraints(layout, plan)`
  —— **`plan` 是必填参数，故意不给默认值**：漏了它提示词里就一条 demand 行都没有，
  而 AI 会照样编出一条链来（不报错、跑得通、数字全错，`TODO.md` §16 那类假绿灯）。
- **指纹改成"布局 + 计划"的合成** —— 只算布局的话**改需求不会触发自动保存**，
  而它**不报错**。这是本切片最容易漏的一处，单独有一条测试钉它。
- `_write_now()`：两个落点（方案里的 `layout.json` + 项目里的 `demand.json`），
  **两道哨兵闸都要过**；顺序是先布局后计划（反过来会留下"需求变了、布局没变"的半截状态）。
- **需求 UI 修好**（用户当场指出的三点）：
  · **表头**（梁型/数量/放行h/架梁h/截止h）—— 在 `Workbench.tscn` 里，
    而且**列宽由表头说了算**（`_demand_col_widths()` 从它读），代码不另抄一份；
  · **空态**一句"点下面的「＋ 添加需求行」开始"；
  · 页签标题写明**属于项目、所有方案共用一份**；没有项目时整块灰掉并说清为什么；
  · 每格一份 tooltip（梁型那格特意写了"必须与 `[[routes.梁型]]` 对应"）。
- 右栏从 300 加宽到 **420**（跟 `AiPanel` 一致）—— 需求行有 7 个控件、
  约需 400px，而 `SpinBox` 缩不到 70px 以下，300 里**物理上放不下**。
  面板是浮层，加宽**不动画布矩形**那条约不变式。

**新的牙**（`tests/test_demand_project_level.gd`）：
1. 改需求触发自动保存（**读磁盘比对**，不拿 `is_dirty()` 当证据 —— 同源不能互证）；
2. ★ **改需求必须改指纹**（① 的根因，单独钉一次）+ 反向对照"改布局也照样要变"；
3. 老 `layout.json` 里那份需求**没丢**（进 `legacy_demand` + 有告警），
   而**新写出去的 `layout.json` 里不该再有 `demand`**；
4. 项目里那份**坏了 → 整个项目都不打开**；5. 两个方案**共用同一份需求**，
   且计划**不该落在方案目录里**。

**第 4 条是测试当场抓出来的设计漏洞**：原来的写法是"读不出来就换成空计划 + 弹一句" ——
而 `AppState.project_dir` 一落上，**自动保存下一次轮询就会拿空计划把那文件覆盖掉**，
而它也许还能救。改成拒绝打开（跟切片 1 拒绝坏哨兵同一条规矩），
并在测试里断言**那份坏文件一个字节都没被动过**。

**还欠着的**：
- **架梁节奏（`[install]` 的 `start_h` / `per_day`）还没有入口**。它在 `ScenarioParams` 上、
  除了 `scenario_overrides` 的白名单之外**没人设过**，所以 `demand.toml` 的 `[install]` 节
  **永远是空的**。它跟需求是同一个"制梁计划"概念，**该跟上来**
  （那时候 `demand.json` 要加两个字段 + 升版本号）。
- 需求行的**逐片指定**（`beam_id`）没有界面 —— 数据模型支持，UI 没给。


## 切片 3 记录（2026-09-21）

**入口变了**：`project.godot` 的 `run/main_scene` 换成 **`scenes/picker/ProjectPicker.tscn`**。
启动 → 选项目 → 选方案（可新建：空白，或从现有方案复制）→ `change_scene` 进工作台。

**"独立场景"这个决定是怎么被验证的**：`tests/test_picker.gd` 的第 ④ 条 ——
**`AppState` 空着时工作台给一份空画布**。18 个测试/工具脚本直接 `load("Workbench.tscn")`
走的就是那条路；那条不成立，它们全挂。所以这一条不是"兼容残留"，
是**那条决定的牙**。

**交接契约单独成了一个函数**：`ProjectPicker.bind_app_state(project, scheme)` ——
只写 `AppState` 那四个字段，别的什么都不做。之所以要把它拎出来：
**它是两个场景之间唯一的约定**（这里写什么，`Workbench._ready()` 就按什么打开），
而两处分散在两个文件里。拎出来才**能单独验**。

**"← 回选择页"**：销毁工作台（换方案 = 新的一次会话，不是切模式）。
⚠ 走之前**先落一次盘** —— 自动保存是 0.5 秒一轮询，而那半秒里的改动会跟着一起没。
写不进去就**别走**（走了那一版就真没了）。回程**只松开方案那一层、留着项目** ——
选择页据此直接落在该项目的方案列表上。

### 三处实测抓出来的东西

1. **`_refresh_scenario_label()` 会空指针**：从选择页进来时 `_ready()` 先
   `_open_scheme_in()`（它里头会调到这里），而布局要再往后一步才载入。
   **每次从选择页启动都会报错**。改成 `_layout` 为空时按 `0 站 · 0 梁` 显示。
2. **`test_picker.gd` 一度是假绿灯**：脚本没编译起来时，每个 `call()` 都打一句错就
   返回 null，而断言**安静地全过** —— 它打印了 `PICKER OK`。
   修法是**先确认选择页真的起来了**（`_list_box` 非空才说明 `_ready()` 跑过），
   否则后面的断言全部失去意义。跟仓库里"够不着的断言等于没写"是同一类，
   只是更隐蔽：**这次是断言跑了，但被测对象根本没在场**。
3. **`name` 参数遮蔽 `Node.name`**（跟 `ConfirmDialog` 那次同一个告警）——
   告警闸门当场拦下，改名 `project_name` / `scheme_name`。

### 一处刻意留的口子

`ProjectPicker.projects_root`（空 = `Paths.projects_root()`）：**让测试把项目列表指到别处**。
不留它，测一次就要往用户的真 `projects/` 里扔临时目录。同样的口子在
`KeyStore.settings_path` 上早就有（"试装、CI、多套配置时用"），这里跟它保持一致 ——
**只是一个数据字段，不是一条运行时的分支**。

### 还欠着的

- **方案摘要里没有 makespan** —— 要等切片 4 的 `report.json`（现在只有"站数 / 轨道数 / 跑过几次"）。
- `projects/xxx/` 这个目录在磁盘上（`project.json` + `layout.json`，今天 10:31 的）——
  **不是我造的，也没动它**。如果确认是废弃的，随时可以删。


## 切片 4 记录（2026-09-21）

### 先修的那颗雷（不修的话对比功能第一跑就是死的）

`beamyard/scenarios.py::save_results()` 的 `json.dump` **默认 `allow_nan=True`**，
而 `completion_stats()` 在 `n < 2` 时把 `ci_lo/ci_hi` 设成 `float("nan")`（那是有意的 ——
"样本太少，没有有效区间"），前端试运行又**写死 `-r 1`**。于是：

- Python 的 `json.load` **认得**裸 `NaN`，所以**在后端这边看不出任何问题**；
- 而 `jq` / JS / **Godot 的 `JSON`** 都不认 —— **整个文件解析失败**。

改法：抽一个 `_json_safe()` 递归把非有限数换成 `None`，`dump` 前过一道。
牙在 `tests/test_report_json_strict.py`（**直接构造 n=1 的结果**，不真跑仿真 —— 0.1 秒，
而且咬得准）：逐行查没有裸 `NaN`，再用 `json.loads(..., parse_constant=...)` 把
"严格解析"这件事**真的做一遍**。验过有牙：把 `_json_safe` 拿掉，当场红。

### 让每个 run **自描述**

`runs/<戳>/` 从一个"认不出自己"的目录（只有 trace + report.txt + layout）补成：

```
trace.json  report.txt  report.json★  layout.json  scenario/process/demand.toml★  variant.json★
```

- `report.json` = 后端 `--export-json`（`parse_gate.trial_argv()` 多传两个参数）；
- 三份 TOML 拷进去 —— **有了它们，一个 run 目录自己就能重跑**；
- `variant.json` 记 `station_count` / `beam_count` / **`layout_digest`** ——
  时间戳分不出"换了布局"和"只是重跑"，它分得出。

牙在 `test_generate_session.gd`：**真的用 Godot 的 `JSON` 去读那份 `report.json`** ——
这一条才是那颗雷的牙（断言"文件里有某段字符串"抓不到它）。

### 对比表

`RunCompareDialog.tscn|.gd`，入口在回放面板的「对比…」。

| 方案 | 时刻 | 站数 | makespan | 架梁满足率 | 产能 | 瓶颈 |
|---|---|---|---|---|---|---|

- **跨方案**（扫项目下**所有**方案的 `runs/`）—— 那才是"换个摆法会怎样"；
- 瓶颈 = 利用率最高的那个资源（换了摆法到底松了哪个环节）；
- 满足率**优先 `meet_install_pct`**（"产成 ≤ 架梁时刻"才是这个场的口径），没有才退回 `meet_due_pct`；
- ⚠ **老 run 没有 `report.json` 也照列**，指标那几列标「—」——
  静默跳过会让用户以为"那次没跑过"，而它明明躺在 `runs/` 里。

### 「用这份布局继续」

比完发现第一套更好，切回去。

⚠ **动之前先把现在这份抄成 `layout.bak-<戳>.json`**：它会**不可逆地覆盖** `layout.json`，
而当前这份**可能从没跑过** —— 也就是磁盘上唯一的一份。不留这一手，就是"切个方案把自己
刚才的活吃了"。抄不出备份就**干脆别动手**（`test_run_compare.gd` 验过有牙：把备份那段
短路掉，当场报"不留这一手就是把自己刚才的活吃了"）。

它**不走** `_guard_dirty()`：那条路是"问一句要不要丢"，而这里**不丢**（有 `.bak`）——
拿一个已经处理掉的风险去烦人，跟静默丢改动一样坏。

### 回归

**Godot 43/43、pytest 231 passed**（228 + `test_report_json_strict.py` 3 条）。


---

# 第三轮：入口统一到 AiPanel（2026-09-22，提交 `c447162`）

## 起因

用户定的：

> 需求和这三个参数（`completion_event` / `dispatch` / `reliability`）的入口**统一到 AiPanel**，
> 然后模式一「工艺与需求」面板**直接删了**。
> ……应该有个单独的按钮吧？能够折叠展开？

**方向比现状更贴原设计**：`DEVELOPMENT.md §1.2` 写的是编辑器"只承载布局……工艺参数不进入编辑器"，
而那个页签里的**工艺说明**自己就写着"自然语言，供 AI 对话"——搬进 AiPanel 是**回原位**。

**更要紧的是流程**：原来「改需求」在模式一、「试运行」在模式二 —— 想调一下需求再跑，
得**跨模式往返**。而需求/节奏/参数/工艺说明**全都是喂给试运行的东西**。

**用户补的那条决定了形态**：要能"通过 AI 对话解析需求" → 结果必须就在对话旁边
（对话框会把它藏起来）→ **全内联**；加**折叠**（默认展开，折叠时一行摘要）。

## 进度

| 切片 | 内容 | 状态 |
|---|---|---|
| 1 | `_plan` 搬到 `AppState`（纯重构，行为零变化） | ✅ |
| 2 | 补洞 —— `GenerateSession.set_plan()` + 反手调 `set_layout()` | ✅ |
| 3 | 控件搬家（AiPanel 新增三块 + 模式一删页签，**两半同时落**） | ✅ |
| 4 | 三个方案级参数控件 + `tests/test_scenario_params_ui.gd` | ✅ |

## 片 2 那个洞（**早就在那儿，不是这次带出来的**）

`GenerateSession._init` 直接收下调用方**一直在改的那个 `_layout` 对象**（不是快照）。
于是 `set_layout()` 里那句"内容变了没有"变成**拿它跟自己比** —— 永远相等、永远不作废，
**而且不报错**。

**影响要说准**：**不是"数据会错"，是"声明会假"** —— 配置本身按新场地生成（那是对的），
错的是 `generated.json` 里那句 `"tested": true` 和那个 makespan，它们来自**旧场地那次**试运行。
没验过的配置照样能落盘（会弹"没验过"确认框），所以**没有静默丢数据**。

**两层都验过**：① 别名本身 —— 断言实测红（`s.layout == wb._layout` 成立）；
② 下游后果 —— 在模式一改一个站的名字、切回模式二，`trial["ok"]` 确实被作废。

`set_plan()` 形状**照抄 `set_layout()`**：内容没变就早退（否则每次进模式二都白作废一次成绩），
变了就走 `_invalidate_trial()` —— 那是注释点名的**唯一出口**（"一版一票"）。

## 过程中露出来的三件事

1. **新建空项目后顶栏显示上一个工程的梁数**（片 1 搬 `plan` 时露的）；
2. **`OptionButton` 没有"没选"占位 → `fcfs` 永远选不上**（片 4 写的时候露的）：
   第 0 项是**真值**，而 `selected > 0` 那条判断把第 0 项永远挡在外面。
   修法是两个下拉都加 `（不指定，用默认）` 占位。牙在 `test_scenario_params_ui.gd`
   （断言"第 0 项 text 含『不指定』" + "`item_count` == 真值数 + 1"）。
3. **测试夹具跨次累积**（每跑一次加 3 行，`n0 = 12` 而不是 1）—— 夹具建目录前先整个删掉。

**另有两次假绿灯**：方法搬走后 `call()` 只打一句错就返回 null，断言退化成"空 == 空"。
修法是在断言之前先确认**人和物在场**（`_expect(_ap != null, …)` / `_expect(_s != null, …)`）——
跟切片 3 那次 `test_picker.gd` 是同一类，只是这次断言跑了、被测对象不在场。

## 还欠着的 / 待定

- **`completion_event` 升不升项目级 —— 没拍板，本轮没动。**
  它是**量尺**（不改变仿真里发生的任何事，只改变从哪一刻算完工，
  `model.py:671-676` 就一句 `pick`）。两套布置用不同口径算出来的 makespan摆在一起，
  比的是两把尺子 —— 跟"需求升项目级"是同一个论证。
  **代价**：界面不会拦你"两个方案各用一个口径各跑一次再拿去比"，而**那种错不报错**。
  最省的兜底是在对比表加一列"口径"。
- **AI 解析需求 / 参数** —— 用户想要的下一步，**另一片、而且大得多**：
  提示词要改（`prompt_builder.gd:295-296` 现在明写"不要写 `[[demand]]`，写了会被拒"）、
  节级闸（`section_gate.gd:28-29`）要从"挡"改成"放行+校验"、
  **要加一条"AI 输出 → 编辑态"的路**（现在完全没有，且撞上 `parse_gate.gd:87`
  "前端没有 TOML reader"），再加一个确认步骤。**片 3 是它的地基**。

## 回归

**Godot 45/45、pytest 231 passed**（新增 `test_plan_invalidates_trial.gd` /
`test_scenario_params_ui.gd`）。

> ⚠ **跑法**：`godot` **不在 PATH 上**，批量循环里写 `godot` 会让 45 个测试**全红**——
> 而那是"命令找不到"，一条测试都没跑，看起来却像全崩了。用全路径：
> `"/c/Users/Lenovo/Desktop/Godot_v4.7-stable_win64_console.exe"`。
