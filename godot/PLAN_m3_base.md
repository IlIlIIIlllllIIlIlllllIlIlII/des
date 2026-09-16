# 计划：布局推导收口 + 前端字段对齐引擎（M3 的地基）

> 状态：**切片 A 已完成**（2026-09-16，验收全绿）；**切片 B 未开工**。执行完请删掉本文件，或把结论并入 `TODO.md`。
> 相关：`TODO.md` 第 9、10、13 条；`DEVELOPMENT.md` 第 4、5 节。
> 本文件写给冷启动的执行者：里面每条事实都带 file:line 或实测数字，不必重新推导。

---

## 1. 为什么要做这个

目标功能 **M3「AI 对话定工艺并生成配置 + 试运行」整块未建**：`scenes/generate/`、`scripts/claude/claude_client.gd`、`scripts/sim/run_job.gd` 全不存在，`scenes/main/main.gd:29,36` 是 toast 占位，全仓库没有任何 `OS.execute` / `HTTPRequest`。

已定架构：**AI 出全量三份 TOML，落盘前由确定性代码强制覆盖"布局那一半"**（容量/轨道/移动体/池/需求行）。这条架构把两件本来不急的事变成了前置：

### 前置 1：那个"覆盖者"本身是错的（TODO 第 9、10 条）

实测（`godot/tests/gen_fallback.gd` 跑 `config/raceway_demo/layout.json`）：

```
生成器:  positions = ['f1f','f2f','rebar','cure1','cure2','cure3','sto1','tru']
手工版:  positions = ['f1f','f2f','f3f','jigs','cure1','cure2','cure3','sto1','sto2','sto3','sto4','tru']
```

**sto2/sto3/sto4 被"同里程去重"塌成一个节点**（4 个存梁台座同在 x=2280、靠 y 错开 10 m，是真实工况）；**边长只算沿轨**，`f1f-f2f` 记 0.4736 m 而真实 15.4736 m。后端跑它 **exit 0**，但结果是 8 片梁全挤 sto1、4/8 片晚架。

⇒ 让错的东西去覆盖，等于把错的钉死。而且 **exit 0 是假绿灯** —— 这条架构的验收标准若不升级，bug 会穿过验收静默固化。

### 前置 2：AI 写对的东西会被静默吃掉（TODO 第 13 条新字段）

`config_schema.md`（M3 的 system prompt 底稿）已完整记录 `at` / `to_bound` 的用法，AI 会照着写。但前端：

| 字段 | 后端 | 前端现状 |
|---|---|---|
| `StepDef.at` | 有 | `route_step.gd` **无字段**，`_routes_lines` 不写，`from_dict` 静默丢 |
| `move.to_bound` | 有 | `toml_writer._move_body`（:268-287）**永远只写 `to`**；validator 白名单（:490）缺它，**判成"未知键"** |
| `TrackDef.kind='path'` | 有 | `track_def.forward_pairs()` 无条件补闭环边；`validate_runconfig:525` **只认 ring，直接拒绝 path**（而生成器自己就在写 path） |
| `ScenarioParams.reliability` | 有 | 数据类/写出/读回**三无** |

### 已存在的地雷

`config/raceway_demo/README.md:4` 写着"三份 TOML 是**生成物**，改布局请改 `layout.json` 后**重新生成**"，而事实（TODO 第 10 条）是那三份**手工写的**。照 README 做会把唯一一份正确的配置覆盖坏。**本轮做完之后这句话才真正成立。**

### 预期结果

布局 → 配置这条路可信（重新生成不再毁配置，拓扑与边长正确）；前端能无损承载引擎的全部工序语义。**之后 M3 才有地基，「试运行」才不是假绿灯。**

---

## 2. 已独立验证的验收锚点

按 **L1**（`(|Δx_px| + |Δy_px|) / 12`）手算，逐段精确复现手工版 `config/raceway_demo/process.toml`：

| 段 | 手工版声明 | L1 算得 |
|---|---|---|
| `f1f-f2f` | 15.473643 | **15.473643** |
| `f2f-f3f` | 20.000000 | **20.000000** |
| `f3f-jigs` | 23.210775 | **23.210775** |
| `cure2-cure3` | 20.738210 | **20.738210** |
| `cure3-sto1` | 115.531 | **115.531** |
| `sto1-sto2` | 10.0 | **10.0** |
| `sto4-tru` | 33.666667 | **33.666667** |

排序键 `(带符号沿轨里程, 带符号横向偏移)` 复现手工顺序 `f1f,f2f,f3f,jigs,cure1,cure2,cure3,sto1,sto2,sto3,sto4,tru`（生成物多一个 `rebar` 自由站，见风险 R3）。

⚠️ **龙门吊轨的边长必须用 L1，不是 `_edge_len_m`** —— 后者把"吊具横摆"建模成"轨上投影顶点↔站点顶点"的边（`rail_path.gd:104-111`），两侧工位在钢轨同侧时会算成 `|Δ沿轨| + 距轨和`：实测 `f2f-f3f` 会从 20.0 变成 30.0、`f3f-jigs` 从 23.21 变成 53.21。**台车环保持 `_edge_len_m` 不动**（两条口径各有各的权威，不统一）。

---

## 3. 范围

**做**：切片 A（布局推导收口）+ 切片 B（前端字段对齐引擎）。两者各自可独立验收，建议按序做、各自提交。

**不做**：C（Claude 客户端 / GenerateDialog / RunJob 试运行 / 设置页）。理由见下面第 7 节的"下一步"。

---

## 4. 切片 A：布局推导收口

### 4.1 改动清单

**`godot/scripts/util/generator_util.gd`（主战场）**

- 新增 `_rail_frame(sd, layout, p0, dir) -> Dictionary{frame: Vector2(along_px, lat_px), pos: Vector2}`：
  （返回两个量而不是一个 —— `frame` 只用于**排序**；算边长要的是**世界像素** `pos`，
  因为 L1 是 `|Δx_world| + |Δy_world|`，而 `along/lat` 只在轨轴对齐时才等于世界的差值。）
  - 位置取 `RailPath.station_pos(sd, layout)`（`rail_path.gd:150-163`，纯函数，认 `rail`+`offset_m`），**不是** `sd.pos_px`（挂"返回线/非前进线"的站 `pos_px` 从来没被派生过，恒为 (0,0)）。
  - **不做 clamp** —— 现在 `t = clampf(dot/len, 0, 1)` 再乘回去，等于把轨外工位挪到轨端、丢掉真实距离。
  - `lat = (pos - p0).dot(dir.orthogonal())`，符号与 `rail_path.gd:93` 的 `gantry_normal()` 一致。
- 新增 `_l1_edge_m(a, b, scale) -> float`：`maxf((|Δx|+|Δy|) * scale, 0.01)`。下限 0.01 m 同时满足后端 `>0`（`config.py:430-431`）与前端 `validate_runconfig` 的 `len<=0` 报错（`toml_writer.gd:537`）。
- 改 `_build_non_pallet_rings`（:434-488）：
  - **删掉 :460-465 的 `dedup` 整段**（不是换一种去重 —— 合并节点正是 bug 本身）。
  - :459 排序键改两级：**主键沿轨里程升序，次键带符号 `lat` 降序**（`absf` 或升序都会把并行工位排乱，
    升序实测会得到 `sto4,sto3,sto2,sto1`）。⚠️ 注意符号：`gan` 轨 `dir=(1,0)`、`orthogonal()=(y,-x)=(0,-1)`，
    所以 `lat = 480 − y`，**sto1 是 +180**。两处并列都只有"降序"能复现手工顺序：`f2f/f3f`（同为 along 561.4707）
    手工写 f2f 在前（lat −60 > −300），`sto1..4`（同为 2280）手工写 sto1,sto2,sto3,sto4（+180,+60,−60,−180）。
    水平轨上次键降序 ≡ 同一里程时画面从上到下（y 递增）。
  - :477-478 边长改 `_l1_edge_m`。`kind='path'`、`positions` 插入序、`start = entries[0].id`、movers 段保持不变。
  - `SERVED`（:435）**加 `"jigs"`**（验收要求 jigs 在轨上；是放宽不是收窄）。
- 非跑道折返分支（:111-192）：**gantry 分支同病** → 改**两处**：投影入口 :144-145（去 `clampf`、走 `_rail_frame`）与边长 :157-159 / :163-168（换 `_l1_edge_m`）。只改边长不改入口 = 横向照样丢。pallet 子分支的 entry 就在轨上、横向恒 0，换 L1 与旧 `|Δoffset_m|` 数值等价。**拓扑一个字节不动**（仍是 `kind='ring'` + `_r` 副本 + 两条 1 米换向边）。该分支的 `SERVED`（:111）**也要加 `jigs`** —— `SERVED` 有两份。
- 新增 `ensure_derived(layout)`：`rails` 非空才 `build_tracks_from_rails`，否则 no-op。**这是"每次现算"的唯一入口**，也是老布局（`demo_ring` v1 无 rails）不被破坏的关键。
- （可选清理）`_offdiff`（:513-516）已是死代码。

**`godot/scripts/data/yard_layout.gd`**

- `to_dict()`（:65-88）：**`if rails.is_empty()` 才写** `"tracks"` / `"movers"` / `"mover_pools"`（必须带条件，见下条）。
- `from_dict()`（:91-163）：保留读取，但读完后 `if not l.rails.is_empty(): 清空这三块`。**有 rails ⇒ 一律现算；无 rails ⇒ 保留**（那是 v1 `ring` 迁移与老 v2 布局的唯一权威，丢了就真没了）。
- **不动** `LayoutIO.load` 的版本守卫，**不升** `SCHEMA_VERSION`（`load` 只认 1|2，升了所有夹具与 `results/` 都会炸）。

**`godot/scripts/claude/config_fallback.gd`**

- `build()`（:9-23）开头调 `GeneratorUtil.ensure_derived(layout)`（现在靠调用方先跑）。
- `build()` 补 `cfg.scenario = sc` —— `_build_runconfig`（:196）只 `RunConfig.new()`，从不设 scenario；不补，validator 里"池名与资源键冲突"那条拿的是空 `extra_resources`，**形同虚设**。

**`godot/autoload/app_state.gd`**

- `hard_constraints_text()`（:39-70）首行加 `ensure_derived(current_layout)`，**输出形状一字不改**。它现在是**死代码**（全仓库零调用点），本切片只让它有真实数据源，**不接调用点**（M3 的 PromptBuilder 负责）。

**`godot/scenes/editor/layout_editor.gd`**

- `_rebuild_tracks()`（:273-282）与 `_do_save()`（:1668-1680）**不动**（内存里仍要派生：画折线、落挂轨站 `pos_px`）。
- `TrackLayer`（:2651-2725）的"旧 v2 无 rails"分支**保留**，只加注释说明 rails 布局走 `_draw_rail`。

**测试**

- `tests/runner.gd:88-119` **必须重写**：改成两条断言 —— ① 有 rails 的布局 save→load 后 `rails/stations/demand` 保住、`tracks/movers` **为空**；② 老格式（有 tracks 无 rails）load 后 tracks **仍在**（兼容规则要有牙）。再加一条"`to_dict()` 的键集合不含那三个键"。
- 新增 `tests/test_gantry_line.gd`：固化本切片病灶 —— gan_line 每条边 >0、`kind=='path'`、`positions` 含 sto1..4 与 jigs。
- 其余（`test_raceway`/`test_transfer`/`test_auto_xfer`/`test_rails`/`test_rail_path`/`dump_default`）**不改**，应原样通过。

### 4.2 风险

| | 内容 |
|---|---|
| **R1** 静默失效 | `to_dict` 去掉三个键后，老前端读新 layout.json **不报错**（版本守卫只认 1\|2）、只是拿到空 tracks。可接受的降级；写进注释："v2 的 tracks 字段已废弃、读到即忽略"。**不要**顺手升 `SCHEMA_VERSION`。 |
| **R2** 会红 | `ConfigFallback.build()` 若无条件重推会打碎 `test_toml_writer._check_process_matches_demo` —— `demo_ring` 无 rails，`build_tracks_from_rails` 开头 `clear()` 会清掉它的 `[tracks.ring]`，生成物与 `config/demo_ring/process.toml` 比对必红，且**配置本身非法**。⇒ `ensure_derived` 的 `rails.is_empty()` 守卫**不是可选项**。 |
| **R3** 验收口径 | 生成物是手工版的**超集**：`rebar`（1080,660）是 SERVED 内的自由站，会插进 `jigs` 与 `cure1` 之间，把手工作 `jigs-cure1 = 78.469279` 拆成 `jigs-rebar = 30.0` + `rebar-cure1 = 48.469279`（L1 可加，和相等）。验收要写："每条手工边**要么直接命中、要么两端之间的相邻边之和相等**"。SERVED 不许收窄。 |
| **R4** 指标位移 | 生成器 `start = entries[0].id` = `f1f`，手工版改成了 `cure1`，差 78.47 m ≈ 0.044 h。**不动这个启发式**（改它需要工序知识）。 |
| **R5** 指标位移 | 生成的链比手工版**少 `hoist_cage`**（`at` + `to_bound`，属切片 B）→ 每条梁少一趟龙门吊，差异集中在龙门吊行。**别拿 README 的 480.5 h 当硬阈值**，基准用盘上的 `results/raceway_demo/report.txt`（makespan ≈20.02 天、满足率 100%、四个存梁台座各有行），要求差 ≤2%。 |
| **R6** 噪声 | SERVED 加 `jigs` 会让默认编辑器布局与 `raceway_*` 夹具的龙门吊轨多一个节点；已核对**无测试断言这些轨的节点集合**，不会红。同时非跑道布局的龙门吊轨边长会从 `|Δ沿轨|` 变 L1（横向计入），这是**修正**。 |
| **R7** 已知不修 | 回放画大车走 `RailPath.carriage_at` + `anchor_of`，横向腿在画面上被吃掉，而 DES 按 L1 计费。属"大车/小车/吊具"三体建模的后续项，提交信息里点一句即可。 |
| **R8** 无回归 | 编辑器 `_do_save` 仍会改内存里挂轨站的 `pos_px`，但 `StationDef.to_dict()` 对挂轨站本来就 `erase("pos_px")`（`station_def.gd:24-27`）→ 文件里仍只有 `rail`+`offset_m`。 |

---

## 5. 切片 B：前端字段对齐引擎

### 5.1 改动清单

**`godot/scripts/data/route_step.gd`**：加 `var at: String = ""`；`to_dict()` 在 `release_at` 之后写 `at`；`from_dict()` 读回。

**`godot/scripts/io/toml_writer.gd`**

- `_move_body`（:268-287）：`to_bound` 为真写 `to_bound = true`，否则写 `to`。键序对齐后端 `config.py:971-986`：`mover, from?, to|to_bound, from_bound?, bind?, occupy?`（与手工版 `process.toml:58` 逐字符一致）。
- `_routes_lines` / `_parallel_lines`：`release_at` 之后、`release_bound` **之前**插 `at`。
- `get_route_header()`（:394-424）：补 `at` 的说明行（对齐 `config.py:922-923`）。
- `validate_route`（:441-506）：
  - move 白名单（:490）加 `"to_bound"`；补"`to` 与 `to_bound` 恰好一个""`to_bound` 与 `bind` 互斥""`bind/occupy/from_bound` 必须 bool"。
  - move 步补查 `release_at != "end"` / `parallel` / `at` / `release_bound` / `release_slot`。
  - wait_free 分支补 `parallel` / `at`；parallel 分支补 `at` / `release_bound` / `release_slot` / `move`。
  - `acquire/hold/release/from` 数组的空串元素与重复元素。
  - **逐条对齐后端 `StepDef.__post_init__`（`config.py:95-224`），不自创规则。**
- `validate_runconfig`（:523-527）：kind 放开为 `ring|path`。

**`godot/scripts/data/track_def.gd`**：`forward_pairs()`（:12-21）按 kind 决定是否补"末位→首位"闭环边（path 返回 n−1 对，对齐后端 `track_forward_edges`，`config.py:421-422`）。**必须与 `validate_runconfig` 同改**，否则 path 轨仍因缺闭环边被判非法。

**`godot/scripts/data/scenario_params.gd`**：加 `reliability: Dictionary`（key → `[mtbf, mttr]`）；`write_scenario` 末尾写 `[scenario.reliability]` 表 —— **必须放在最后**（该表之后再出现的非点号键会归进它）。**若时间紧，这是第一个该砍的项**（现在没有任何布局/工序用到它）。

**`godot/scripts/claude/config_fallback.gd`**：`build()` 调 `TomlWriter.validate_runconfig(cfg)` 并把 `errors` 返回；`build_and_save()` 有 errors 即**不建目录不写盘**。`tests/gen_fallback.gd` 打印 errors 并非零退出。

### 5.2 关键决策

- **"往返"的定义**：前端**没有 TOML reader**（全仓库只有 writer）。所以验证走两条独立路径：
  ① 模型→文本 vs **磁盘上的手工 `process.toml`** 逐字比对（外部基准，沿用 `test_toml_writer._check_process_matches_demo` 的风格）；
  ② 前端写出的文本喂给**后端真解析器** `RunConfig.from_toml_split` —— 这是唯一真正独立的第三方校验，写进验收命令。
  **本切片不新写 GDScript TOML reader**（那是 M3"读回 AI 配置"的正式件，属 C）。
- **`at` 的"节点必须在某条轨 positions 上"校验不做** —— 后端建引擎时已有（`model.py:268-282`），前端生成期易假阳性。
- **不做路由级"release 必须先前已持有"** —— 需整条链演算，后端 `_check_route_acyclic` 已覆盖；前端只做单步互斥/类型/数组检查。

### 5.3 风险

| | 内容 |
|---|---|
| **R9** | 旧断言 `test_toml_writer.gd:120-123`（move 缺 to）仍成立（新规则是"恰好一个"），但**必须新增**"同时给 `to` 与 `to_bound`"的反例，否则新规则没牙。 |
| **R10** 会红 | 只放开 `validate_runconfig` 而不改 `forward_pairs()` ⇒ path 轨仍因缺闭环边非法。**两处必须同改。** |
| **R11** 静默失效 | `RouteStep.to_dict/from_dict` 只有 `runner.gd` 在用（生产路径是 writer 直接读字段）⇒ 测试必须走 `to_dict → from_dict → write_process` **整链**，不能只测 `from_dict`。 |
| **R12** 会红 | 接上 validator 后，任何夹具只要有一处不合后端语义就整批红。已逐条预演 `demo_ring` / `raceway_xfer\|gantry\|2fwd` / 默认编辑器布局都能过；最易踩的是新加的"move 步不许 `release_at='start'` / 不许 `parallel`"，而 `config_fallback` 的小构件（`_move_step`/`_pool_move_step`/`_line_pool_move_step`/`_slot_move_step`）只设 `move` 字典、不会误伤。 |
| **R13** | `config/raceway_demo/*.toml` 是 python 侧 4 个测试的输入（`test_no_floating.py:101`、`test_trace_segments.py:27`、`test_load.py:35`、`test_occupy_order.py:22`）⇒ **本轮不要重新生成它**，前端验收一律写临时目录。 |
| **R14** | `ensure_derived` 让已有内存布局多推一次 —— `build_tracks_from_rails` 开头会 `clear()`，是幂等的；确认即可。 |

---

## 6. 明确不做（防范围蔓延）

1. **不改 `_build_raceway`（:363-431）一行** —— 它的 `_edge_len_m` + `path_via_return` 口径是对的，`test_transfer.gd:160-177` 固化了它。
2. **不把非跑道分支的龙门吊轨从"折返环 + `_r`"改成 `kind='path'`** —— 会改轨拓扑（`_r` 消失、节点数变化），波及 `test_rails` 的 `_r` 断言、`_node_map`/`_first_track_order` 与所有非跑道布局时序。属 TODO 第 4 条收尾，另开切片。本切片只在该分支上把**边长改成 L1**。
3. **不动 `g1.start` 启发式**；**不生成** `hoist_cage` / `at`（手工 `process.toml` 本轮仍是基准件）。
4. **不就地重新生成 `config/raceway_demo/{scenario,process,demand}.toml`**（R13）。
5. **不写 GDScript TOML reader**。
6. **不接 `hard_constraints_text()` 的调用点**；**不动** `LayoutIO.load` 版本守卫；**不升** `SCHEMA_VERSION`。
7. **不把 `RailPath` 的画法改成与 L1 一致**（R7）。
8. **不做 C**（Claude 客户端 / GenerateDialog / RunJob / 设置页）。

---

## 7. 验收

### 切片 A

```powershell
$GODOT = "C:\Users\Lenovo\Desktop\Godot_v4.7-stable_win64_console.exe"
$ROOT  = "E:/WorkingProject/des"
$tmp   = "$env:TEMP\raceway_gen"
Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $tmp | Out-Null

# 1) 生成到临时目录（不碰手工版）
& $GODOT --headless --path $ROOT/godot --script res://tests/gen_fallback.gd -- `
    $ROOT/config/raceway_demo/layout.json $tmp          # 期望 exit 0

# 2) 轨拓扑与边长
Select-String -Path $tmp/process.toml -Pattern "tracks.gan_line" -Context 0,22
Select-String -Path $ROOT/config/raceway_demo/process.toml -Pattern "tracks.gan_line" -Context 0,22
#    硬要求：kind = 'path'；positions 含 sto1,sto2,sto3,sto4,jigs；
#            每条手工边 EITHER 直接命中 EITHER 两端之间的相邻边之和相等（见 R3 的 rebar 拆分）。
#            重点核对：f1f-f2f=15.473643、f2f-f3f=20.0、f3f-jigs=23.210775、
#                      cure2-cure3=20.738210、cure3-sto1=115.531、sto*-sto*=10.0、sto4-tru=33.666667

# 3) 后端真跑（独立于 GDScript）
cd $ROOT
python -m beamyard.main run --scenario $tmp/scenario.toml --process $tmp/process.toml `
    --demand-file $tmp/demand.toml -r 1 --out $tmp/out --export-trace $tmp/out/trace.json

# 4) 指标对齐（基准 = 盘上手工版报告，不是 README 的硬阈值）
Select-String -Path $tmp/out/report.txt -Pattern "makespan|架梁满足率"
Select-String -Path $ROOT/results/raceway_demo/report.txt -Pattern "makespan|架梁满足率"
#    期望：exit 0；满足率 100%；sto1..4 各有非零行；makespan 差 ≤2%（差异集中在龙门吊行，见 R4/R5）

# 5) 前端批量回归 —— 逐个跑，**别写进复合命令**（解析失败会挂死不退出，见 TODO 第 8 条）
cd $ROOT/godot
foreach ($f in Get-ChildItem tests/test_*.gd) {
  & $GODOT --headless --path $ROOT/godot --script ("res://" + $f.FullName.Substring($ROOT.Length+7).Replace("\","/"))
}
#    必绿：runner(M0 OK) / test_raceway / test_transfer / test_rails / test_auto_xfer /
#          test_toml_writer / test_rail_path / test_overlap / 新增 test_gantry_line
```

### 切片 B

```powershell
# 1) 新测试：含 at / to_bound / path 的字段往返
& $GODOT --headless --path $ROOT/godot --script res://tests/test_toml_fields.gd   # 期望 TOML FIELDS OK

# 2) 独立第三方解析：前端写出的文本喂给后端解析器
python -c "from beamyard.config import RunConfig; c=RunConfig.from_toml_split(scenario_path=r'$tmp/scenario.toml', process_path=r'$tmp/process.toml', demand_path=r'$tmp/demand.toml'); print({k:(v.kind,list(v.positions)) for k,v in c.tracks.items()})"
#    期望：gan_line kind='path'；无异常

# 3) 手工版的三个字段逐字保住（外部基准）
Select-String -Path $ROOT/config/raceway_demo/process.toml -Pattern "^at = |to_bound|^kind = 'path'"
#    期望 test_toml_fields.gd 对以下三处的写出结果与之逐字相同：
#      at = 'jigs'（rebar_bind 块）、move = { mover='g1', from_bound=true, to_bound=true }（hoist_cage 块）、
#      kind = 'path'（gan_line 块）

# 4) 后端全绿 + 前端关键测试
python -m pytest tests -q     # 220 passed（同时证明没重新生成 raceway_demo 的 TOML）
& $GODOT --headless --path $ROOT/godot --script res://tests/test_toml_writer.gd
& $GODOT --headless --path $ROOT/godot --script res://tests/test_rails.gd
& $GODOT --headless --path $ROOT/godot --script res://tests/test_transfer.gd
```

**`test_toml_fields.gd` 的断言要有牙**（本仓库规矩：两边各自独立算，不许同源循环论证）：

1. **模型→文本 vs 磁盘基准**：读 `config/raceway_demo/process.toml`，抽出 `name='rebar_bind'` 块里的 `at = …` 行、`name='hoist_cage'` 块里的 `move = { … }` 行、`[tracks.gan_line]` 块的 `kind = …` 行；在 GDScript 里手工构造等价模型，写出后按去注释+trim 逐字比对。**基准来自人工文件，不是自己的输出。**
2. **模型→dict→模型→文本**：`to_dict → from_dict → write_process`，断言三处字段仍在（这是"读回"的牙）。
3. **path 的边数**：`TrackDef{kind='path'}.forward_pairs().size() == positions.size()-1`，且磁盘块里 `edges.` 行数 == `positions` 个数 − 1（与外部基准互为验证）；负例：kind='ring' 缺闭环边 → `validate_runconfig` 必须报错。
4. **互斥/类型负例**（每条都要报错）：`at`+`move`、`at`+`parallel`、`at`+`wait_free`、`to` 与 `to_bound` 同时给 / 都不给、`to_bound`+`bind`、`to_bound='yes'`（非 bool）、move 步带 `release_at='start'`、wait_free 步带 `parallel`。
5. **正例**：把合法件拼成完整 `RunConfig`（两条轨 + mover + 池），`validate_runconfig` **必须为空**，`write_process` 输出含全部三个字段。

---

## 8. 下一步（不在本计划内）

C 之前先做一次**人工验证（零代码）**：把修好的 `hard_constraints_text()` 输出 + `resources/docs/config_schema.md` 一起喂给 Claude，让它只出工序链，看产出的 `process.toml` 能否在后端跑通、且 `validate_runconfig` 为空。

这直接回答 **C 最大的不确定性**（提示词够不够），再据此设计 `claude_client.gd` / `GenerateDialog` / `RunJob`。

C 的已知落点（供后续参考）：
- 缺件：`scripts/claude/claude_client.gd`、`prompt_builder.gd`、`claude_io.gd`、`scripts/sim/run_job.gd`、`scenes/generate/GenerateDialog.tscn|.gd`、`scenes/settings/SettingsDialog.tscn|.gd`；`main.gd:29,36` 两个占位分支。
- 已有：`config_fallback.gd`、三个 autoload（`AppState`/`KeyStore`/`Jobs`）、`scripts/sim/paths.gd`、`resources/docs/config_schema.md`（289 行，已含 `at`/`to_bound`/`occupy`/并行/`path` 轨/自检清单）。
- 设计细节见 `DEVELOPMENT.md` 5.1–5.6。
- **验收标准要从"exit 0"升级为"exit 0 且结构自检通过"** —— 否则第 1 节那个假绿灯会穿过验收。