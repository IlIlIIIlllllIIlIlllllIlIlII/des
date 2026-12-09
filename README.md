# 梁场离散事件仿真（DES / simpy）

基于离散事件仿真（DES）+ Python `simpy`，对预制梁场（precast beam yard）建模：
把"钢筋笼 → 模板安装 → 浇筑 → 养护 → 拆模 → 张拉 → 压浆 → 移梁 → 存梁 → 装车运出"这条
**工序链**和**资源容量**（台座、模板、龙门吊、存梁台位……）翻译成离散事件模型，回答四类问题：

1. **产能 / 工期验证**：某型梁 N 片、截止 d 天，现有资源能否按期完成？
2. **资源瓶颈识别**：谁满负荷、谁在排队（利用率 / 等待 / 队长）。
3. **资源配置优化**：扫台座数、模板套数、存梁位数……找满足工期的最优组合。
4. **随机扰动分析**：节拍用三角分布、设备可故障，多次复现（蒙特卡洛）求 makespan 的
   期望、标准差与 95% 置信区间。

## 快速开始

```bash
pip install simpy matplotlib pytest

# 基线方案：30 片梁，8 次复现，文本报表 + 利用率图 + 甘特图
python -m beamyard.main run --seed 42 --plot --gantt --out results/

# 一键输出全部产物：报表 + 利用率图 + 利用率曲线 + 甘特图 + 动画 + JSON
python -m beamyard.main run -r 1 --all --out results/
# （文字报表始终会写入 results/report.txt；各产物由对应 flag 控制，
#   只跑 --animate 就只有 sim.gif 更新——用 --all 一次全出）

# 台座数敏感性 4..8：每次 20 复现 + 对比箱线图 + 推荐配置
python -m beamyard.main sweep -k beds -v 4 5 6 7 8 -r 20 --out results/

# 自定义需求计划：CSV 读入 + 甘特图
python -m beamyard.main run --demand-csv demand_br1.csv --gantt

# 生成 / 使用 TOML 配置模板（三独立文件 + 合并视图）
python -m beamyard.main init-config config/
#   → config/scenario.toml（资源数量）  config/process.toml（施工工序流程）
#     config/demand.toml（梁数+架梁计划） config/base.toml（合并视图）
python -m beamyard.main run --scenario config/scenario.toml \
    --process config/process.toml --demand-file config/demand.toml -r 30
python -m beamyard.main run --config config/base.toml -r 30   # 合并视图等价

# 导出 JSON 供二次分析 / 无 pytest 的自检（C1/C2/C5）
python -m beamyard.main run --export-json results/base.json
python -m beamyard.main selfcheck
```

时间单位：**小时 (h)**，报告中按 24h/天换算。连续时钟（不设班次）。

## 配置文件（三个独立文件）

```bash
python -m beamyard.main init-config config/   # 一次生成全部模板
```

| 文件 | 管什么 |
|---|---|
| `config/scenario.toml` | **资源数量**：台座 `beds`、模板 `form_sets`、龙门吊 `gantry_cranes`、存梁台位 `storage_capacity` 等 + 行为/统计参数 |
| `config/process.toml` | **施工工序流程**：`[[routes.梁型]]` 工序链（每片梁走哪几步、各步占哪些资源、顺序如何），可增删/调序 |
| `config/demand.toml` | **梁数与架梁计划**：`[[demand]]` 行（qty=总梁数、release_time/due_h/install_h）；架梁节奏可选放 `[install]` 节 |

三个文件**可单独改、单独用**（没给的部分用内置默认）：

```bash
# 只定制工序流程，其余用默认
python -m beamyard.main run --process config/process.toml

# 只定制资源数量（还能再叠加命令行覆盖）
python -m beamyard.main run --scenario config/scenario.toml --beds 8 -r 20

# 在 demand.toml 末尾追加架梁节奏（[install] 节）后运行
[install]
start_h = 240.0
per_day = 1.0
```

> **自动加载**：只要 `config/` 目录下存在这三个文件，**不带任何配置参数裸跑 `run`/`sweep` 也会自动加载**（stderr 会提示"已自动加载配置"）。所以平时改完文件直接 `python -m beamyard.main run` 即可；显式给了 `--config` 或 `--scenario/--process/--demand-file` 时不再自动加载（以显式为准）。

## 目录结构

```
beamyard/
  config.py     参数 dataclass + 工序链 route 表 + 默认需求 + TOML 模板导出/回读
  data.py       需求计划（CSV 读写 / 随机生成 / 校验）
  model.py      simpy 内核：资源、单梁进程、watchdog、可复现 RNG
  monitor.py    统计采集（与模型解耦）+ 资源指标聚合（利用率/等待/队长）
  scenarios.py  多复现聚合（t 置信区间）、参数扫描、推荐配置
  evaluate.py   方案总评：等级、卡点（产能/等待/被堵）、阻塞链、风险与建议
  analyze.py    文本报表 + 利用率柱状图 / 甘特图 / 方案对比箱线图
  main.py       CLI（run / sweep / init-config / selfcheck / check-trace）
```

## 建模约定（重要）

### 工序链 = 表驱动（核心扩展点）

工序链在 `config.DEFAULT_ROUTES` 中用 `StepDef` 元组定义。**每片梁沿表逐步执行**，每个 step 用
三组资源键字段描述引擎行为（见 `config.py` 模块 docstring）：

| 字段 | 含义 |
|---|---|
| `acquire` | 本步需**新获取**的资源（已持有的自动跳过），按全局锁序递增获取 |
| `hold` | 本步新获取且需**跨步保留**的资源（必须 ⊆ acquire）。未 release 的旧持有自动延续 |
| `release` | 本步要释放的已在手资源 |
| `release_at` | 释放时机：`"end"`（默认）本步作业完成后释放（如拆模完成台座才空出）；`"start"` 本步开始前先释放再获取（如装车一开始存梁位就腾出，同时避免与龙门吊的循环等待） |
| `at` | 本步开工（资源到手）后把荷载放到这个轨道节点（如 `jigs3`）；位置持续到下次搬运。资源释放 ≠ 位置释放 |
| `produces` | 产成口径：标在**入存梁/交付**那一步，KPI 用它算完工，不再靠步名 `move`。老配置没有该字段时仍按 `name == "move"` 兜底 |
| `hand_off` | **只用于 parallel 步**：分支结束时交给主路线继续持有的资源（分支里 `hold` 的胎架等）。join 后主路线用 `release` 归还；必须与各分支实际交回的集合一致 |
| `hand_off_bound` | **只用于 parallel 步**：分支结束时交给主路线继续持有的**绑定实体**（`bind` 的台座/池槽、`occupy` 的模板位）。列池名/工位名即可；运行时成员名借池名放行 |
| `release_bound` | 普通步：释放 `move.bind` 绑定的移动体（台座），台座卸完梁才回停车区 |
| `release_slot` | 普通步：释放 `move.occupy` 占住的**全部**目标位资源（存梁位等） |
| `release_slots` | 普通步：只释放名单里的目标位。台座 `form4→cure4` 后只放 `form4`，不能把刚占上的 `cure4` 一起放掉；与 `release_slot` 二选一 |
| `load` | 本步 `at`/`move` 作用的产出物 key；空 = 主梁。多产出物时由流程编译器写 `流id/art_key` |
| `produces_loads` | 本步开始时创建这些产出物 Load（如绑扎产出顶板骨架）；主梁 Load 从 t=0 存在，不在其中 |
| `consumes_loads` | 本步结束时移除这些产出物 Load（如入模/装配后骨架并入梁体） |

**增删工序、调整先后顺序（如"先拆模再养护"）只改这张表，`model.py`/`monitor.py` 一行不用动。**
例如把默认"养护占台座 → 拆模释放"改成"先拆模 → 养护为纯延时"：

```python
StepDef("strip", 7, release=("bed", "form")),   # 先拆模：立即释放台座+模板
StepDef("cure", 48),                           # 后养护：纯延时，不占任何资源
```

真实"拆模后运到养护区养护"则需**新增资源键**（如 `curing_shed`）——**纯配置即可，无需改代码**，
在 `scenario.toml` 的 `[scenario]` 下加一行点式键（键名 = 工序里 acquire/hold/release 用的代号）：

```toml
[scenario]
resources.curing_shed = 2        # 自定义资源：蒸汽养护棚，同时可养护 2 片梁
resource_labels.curing_shed = "蒸汽养护棚"      # 中文全称（报表/图例/行标签）
resource_labels_short.curing_shed = "养护"      # 中文简称（站位动画方框内，宜短）
```

然后 `process.toml` 的 `cure` 步即可 `acquire=['curing_shed']`。内置 8 类之外的资源都这么加；
`resources.键名` 也可以覆盖内置数量（如 `resources.bed = 6`）。
`resource_labels`（全称）/`resource_labels_short`（方框简称）为可选——不配就显示英文键名。
物理顺序的合理性由配置者负责，模型只保证机械一致性。

#### 技巧：如何表达"占住工位直到另一资源可用"（两步持有）

典型场景：钢筋笼在**绑扎区**绑完，要**吊装到台座**、腾出绑扎工位，才能绑下一个。
若只写一步 `rebar: acquire=[rebar_station]`，绑完工位即自动释放，绑扎就能独立于台座跑在前面
（不符合现场）。用"**两步持有**"表达：

```toml
[[routes.B32]]          # 现状：绑完即释放工位（工位独立于台座）
name = 'rebar'
acquire = ['rebar_station']
# 无 hold → 绑完自动释放

[[routes.B32]]          # 改法：绑扎并【占住工位】
name = 'rebar'
acquire = ['rebar_station']
hold = ['rebar_station']

[[routes.B32]]          # 等台座空→吊装上台→【让出工位】
name = 'cage_to_bed'
acquire = ['bed']       # 等 bed 的这段时间，rebar_station 仍被持有
hold = ['bed']
release = ['rebar_station']
```

原理：引擎在一个 step 内**先按锁序 acquire 全部资源、再执行时长**。`cage_to_bed` 等 `bed`
的整个等待期里，上一步 `hold` 的 `rebar_station` 仍被持有 → 工位被占住，直到笼子吊装上台
（`release_at="end"`）才释放。因此 `formwork` 也相应改成只 `acquire=['form']`（bed 已被继承持有）。

**套用要点**：① `hold` 必须 ⊆ `acquire`；② 释放的必须是更早持有过的资源，且新请求按锁序递增
（顺序写错引擎会静态报 `ModelConfigError`，不会静默算错）；③ 两种变体切换只改这三行——
   直接在台座上绑扎 = `rebar` 一步 `acquire=['rebar_station','bed']` 并 `hold=['bed']`；
   有存胎架缓冲、绑完即可绑下一个 = 维持现状（rebar 不加 hold）。

#### 技巧：并行子工序（fork/join）

场景：一片梁的钢筋骨架分**顶板**和**底腹板**两部分，各自占独立胎架、共用钢筋班组，两路**并行
绑扎**；**两部分都完成后**才合拢放到台座、开始浇筑。单线工序链表达不了并行，用并行步：

```toml
# process.toml —— 主路线里的并行步（process_time=0，只声明子路线名）
[[routes.B32]]
name = 'rebar_parallel'
process_time = 0
parallel = ['bind_top', 'bind_bottom']

# 合拢：两路 join 完成后才请求台座
[[routes.B32]]
name = 'cage_to_bed'
acquire = ['bed', 'gantry']
hold = ['bed']

# 文件尾部定义并行子路线（各自占独立胎架、共用班组）
[[parallel.B32.bind_top]]
name = 'bind_top'
process_time = [10, 12, 14]
acquire = ['top_jig', 'rebar_crew']

[[parallel.B32.bind_bottom]]
name = 'bind_bottom'
process_time = [12, 16, 20]
acquire = ['bottom_jig', 'rebar_crew']
```

```toml
# scenario.toml —— 胎架与班组是自定义资源
resources.rebar_crew  = 1
resources.bottom_jig  = 1
resources.top_jig     = 1
```

语义要点：
- **join 门**：台座只在所有子路线都完成后才被请求（上面 `cage_to_bed` 的 `acquire=['bed']`
  在 join 之后执行）——即"两部分都完成才能上模浇筑"；
- **班组争用**：子路线共享 `rebar_crew`，`crew=1` 时两路在班组上串行、`crew=2` 时真并行；
- 子路线各自持独立资源集、结束必须释放干净（校验拦截"结束仍持有"）；子路线内不允许再嵌
  parallel 或 wait_until（v1）；
- **wait_free**：一步等待某资源空闲而不占用（`wait_free = 'bed'`），期间已持有资源保持——
  用于"骨架占着胎架、等台座空出才吊装"，保证实体任意时刻都有物理载体（胎架/台座/存梁区），
  不产生"悬空"等待；
- 资源字段/锁序校验对子路线同样递归生效（写错会 `ModelConfigError`）。

#### 技巧：轨道移动物体（环形轨道走行 / move 步）

环形梁场里台座沿环轨流转、龙门吊在环轨上行走：涉及**轨道分段占用**与**移动定位**
（行程=距离/速度）。引擎支持通用"轨道移动物体"原语：

```toml
# process.toml —— 轨道（v1 仅环形；positions 顺时针，末位连回首位的边长要给全）
[tracks.ring]
kind = "ring"
positions = ["rebar", "bed", "grout", "storage", "truck"]
edges."rebar-bed" = 40.0      # 相邻边长度（米），"storage-truck"、"truck-rebar" 也要给

# 移动体（命名实体，非容量池）
[movers.gantry1]
track = "ring"
start = "rebar"               # 初始位置
speed = 2.0                   # 米/秒

# 工序里的纯移动步：process_time=0，只写 move
# from = 取件点（可选）：带 from 时引擎先从移动体『实际当前位置』空驶到 from，再载运到 to，
#        空驶按实际位置实时算（多梁并发无需写死调度，空驶段在甘特记 'xxx@空驶'）
[[routes.B32]]
name = 'move'                 # 移梁入存梁区建议名 'move'（产成口径约定）
process_time = 0
move = { mover = 'gantry1', from = 'bed', to = 'storage' }
```

语义要点：
- **走行 = 独占移动体 + 顺时针逐边占段**（`ring:A-B` 每段容量 1），行程时间 = Σ边长/速度；
- **防碰撞**：段容量 1 被并发占用即抛错（复用 C2 峰值断言）；
- **定位**：移动体位置跨梁持久（梁2 的 move 从梁1 的落点出发），每复现重置；
- **同向车队无死锁**：持一段只走行不等待、全顺时针 → wait-for 图无环；v1 禁止反向/掉头；
- move 步不触碰普通资源 → 前步 hold 的台座/胎架跨 move 自动延续（吊装途中仍占）；
- 段/移动体自动出现在报表、利用率曲线、站位动画（`resource_labels."ring:rebar-bed"="环轨·钢筋段"` 配中文）。

v1 边界：move 只建模"移动体载梁从当前位置到目标位"；**空车返回/空载重定位不属于任何梁的步**
（多梁连续抓取需配置保证位置自洽）；"台座沿环轨流转"需"移动体跨步停放"扩展（已留接口）。
演示：`python -m beamyard.main run --scenario config/demo_ring/scenario.toml --process
config/demo_ring/process.toml --demand-file config/demo_ring/demand.toml --all --out results/demo_ring/`

### 台座占用语义

`bed` 台座在 `formwork` 步获取并跨 浇筑→养护→拆模 持有，`strip`（`release_at="end"`）
作业完成才释放。张拉/压浆不占台座；移梁只占龙门吊 + 存梁台位；存梁台位在 `load` 步
`release_at="start"`（装车一开始即腾出，且先释放存梁位再申请龙门吊，保证无环）。

### 防死锁硬约束（引擎静态检查 + 运行期断言）

1. 多资源请求严格按**全局锁序**（`build_resource_capacities()` 的键序）递增；
2. **持有高锁序资源时不得再请求更低锁序资源**（否则抛 `ModelConfigError`）；
3. `release` 必须 ⊆ 已持有集合；
4. 存梁中的梁不再请求任何资源 → wait-for 图无环。

### 随机性与可复现

仅用 stdlib `random.Random`。每次复现 `Random(seed + rep_index)`，**同一 seed 两次运行结果逐位
一致**。节拍 = 标量（常数）或 `Triangle(low, mode, high)`。设备故障（可选，非抢占式）在
`ScenarioParams.reliability` 配置 `{资源键: (MTBF小时, MTTR小时)}`，进行中作业不被打断
（偏乐观，量级小时内可接受）。

`dispatch='edd'` 下确定性同样成立：优先级只用梁的静态 `install_h`/`due_h`、平局由需求文件序
显式打破、全链路 priority 类型统一为 `(float, int)` tuple（含设备故障的请求），不依赖 `env.now`
或随机数（见 tests/test_dispatch.py）。

### 完工口径与统计窗口

`completion_event = "storage"`（移梁完成，默认）/ `"ship"`（装车完成）决定 makespan，也用于
考核 due（每片梁各自的 `due_h`）。资源指标窗口 W = 场景 `horizon`，默认 = 本次 makespan。

## 架梁计划与存梁缓冲

梁场是"**连续生产 → 存梁区缓冲 → 按架梁计划被拉走安装**"。默认路线里 `move`（移梁）后有一步
`wait_install`（`wait_until="install"`）：梁持有存梁台位直至**架梁时刻 `install_h`** 才放行，
存梁位因此承载真实的缓冲压力——用来回答"**存梁区该建多大规模**"。

架梁计划的提供方式（二选一或混用，有值的梁优先）：

```bash
# ① 节奏自动排：从第 240h 起每天放行 1 片（未指定 install_h 的梁按间隔 24/per_day 自动补）
python -m beamyard.main run --install-start 240 --install-per-day 1 -r 20

# ② 需求 CSV/TOML 逐片指定
#    CSV: 增加列 install_h（可选）
python -m beamyard.main run --demand-csv demand_with_install.csv
```

```csv
beam_type,qty,release_time,due_h,install_h
B32,30,0,720,240
```

考核：

| 指标 | 口径 |
|---|---|
| `due_h` 自定工期 | 产成/装车 ≤ due_h → "按期"（独立考核，正交于架梁） |
| `install_h` 架梁 | 产成(移梁完) ≤ install_h → "架梁"，否则"晚架" |

**存梁区定容演示**（输出"XX 个台位够不够"）：

```bash
python -m beamyard.main sweep -k storage_capacity -v 3 6 9 12 15 20 \
    --install-start 240 --install-per-day 1 -r 8
# 结果：3/6/9 个台位时产能被存梁位卡住（makespan 36→30 天）；12 个台位为临界点，
#       makespan 降到 27.5 天且按期/架梁 100%；继续加到 15/20 无收益 → 推荐 12。
```

资源表新增"峰占"列（并发占用峰值）辅助判断：容量 < 峰值即会卡产能。

## 在线派工（动态调度）：按架梁计划决定"下一片做哪片"

默认所有资源队列是**先到先得（fcfs）**：谁先到达工序点谁先占资源（产成顺序≈需求文件顺序，
架梁 deadline 不影响生产优先级）。要"根据**当前资源占用 + 架梁计划（install_h）**动态决策生产哪片梁"
（例如多梁型交替架梁时让 deadline 最紧的梁先占台座/龙门吊），把 scenario.toml 的派工规则改为 `edd`：

```toml
# scenario.toml 的 [scenario] 节
dispatch = 'edd'    # 'fcfs' 先到先做（默认，兼容旧行为） | 'edd' 按架梁紧急度在线派工
```

`edd`（earliest-due-date / 最短紧急优先）语义：
- **只重排、不抢占**：进行中的作业不被打断；每个资源队列空出时，在**排队中**挑
  架梁 deadline（`install_h`）最早、其次 `due_h` 的梁做；两者都没有的梁垫底；
- 优先级 = 梁的静态属性（`install_h → due_h → inf`），平局按需求文件序打破 ——
  不依赖 `env.now`/随机数，与 fcfs 一样**同 seed 完全可复现**；
- 台座/龙门吊/移梁轨道段等**所有资源**的排队都走同一条紧急度（同一片梁全链路偏向），
  但收益在"排队处的顺序"：资源恰空时先到者仍直接获得（不重排在岗者）。

配合**多梁型交错架梁**（demand.toml 按实际架梁顺序交替写 `[[demand]]` 块 + `[install]` 节奏
自动给它们按书写顺序排 `install_h` → 放行时刻 B32、T24 交替），生产由 `dispatch='edd'`
动态跟随：demo 中 B32（长周期、install_h 早）产成普遍提前、30 片全按期、总工期略降。

```bash
# 对比同一配置下两种派工
python -m beamyard.main run --config config/base.toml -r 1   # fcfs（默认）
# 把 base.toml 里的 dispatch 改成 'edd' 再跑一行即可对比
```

> 边界：edd 是**每资源队列的在线贪心**启发式，不做全局最优；要把"产能"与"架梁计划"强对齐，
> 还需"倒排投产"（由 install_h 倒推 release_time 的静态基准）等配套手段。

## 倒排投产计划（由架梁计划反推投产时刻）

在线派工（edd）决定**排队时谁先**；这里决定**每片梁何时开始生产（release_time）**——
目标：梁在 `install_h` 前刚好处完进存梁区，既不压爆存梁区（过早产成的 WIP），也不晚架。

```bash
# 自动加载 config/ 配置 → 生成倒排 demand 文件 + 自动验证晚架率
python -m beamyard.main backfill-plan --factor 1.0 --out results/backfilled/demand.toml
# 用倒排需求跑仿真（报表「进场(h)」列会显示后移的投产时刻）
python -m beamyard.main run \
    --scenario config/scenario.toml --process config/process.toml \
    --demand-file results/backfilled/demand.toml --gantt
```

口径：
- `release_time = max(现有, max(0, install_h − lead))`，`lead = 基线实测产成耗时(含排队) × factor`；
- **基线**：先跑 1 次"release 全 0、满负荷同期进场"的仿真，取每片梁实测产成耗时（已含资源排队）；
- **迭代修正**（`--iters`，默认 3 轮）：错峰投放会重排资源竞争——晚放行的急件可能被早放行的
  缓件堵住。每轮把迟到梁的 release 提前一个超期量（只许更早、有下界 0 → 单调收敛），
  直到不再晚架（默认配置 → 架梁满足率 100%）；
- 报表「进场(h)」与「流水(天)」按真实的 release_time 计算（原先是恒 0、恒从 0 起流）。

注意：
- 倒排与 `dispatch='edd'` 是理想搭档：edd 让"晚放行但早架梁"的急件在资源队列里仍能抢先，
  倒排需要的提前量补偿最少；纯 fcfs 下倒排会主动向"早投放"收敛来保架梁满足率；
- 基线是满负荷下的实测估计，工艺/资源变化大时请重跑校准；
- `due_h` 与架梁计划是两个正交考核：倒排对齐架梁而推迟投产时，若 `due_h` 比架梁周期短，
  按期率（due 口径）会下降 —— 属预期，按你的考核口径取舍。

## 动态可视化：过程动画（GIF）

把"整个模拟过程"回放成 GIF 动画（无需 ffmpeg，用 Pillow；已含在依赖里）：

```bash
python -m beamyard.main run -r 1 --animate --gif-frames 120 --out results/
# → results/sim.gif（默认：工序站位图）
```

**工序站位图（默认 `--gif-style layout`）**：一个资源 = 一格方框，被占用时框里显示占用梁号。

```
时刻 12.0h ≈ 第 0.5 天      产成 3/30 · 装车 0/30 · 制梁台座排2
钢筋加工区  [钢筋1 B32-001] [钢筋2 空] [钢筋3 空]
制梁台座    [台座1 B32-002] [台座2 空] [台座3 B32-004]
模板        [模板1 B32-002] [模板2 空] [模板3 空]
浇筑工位    [浇筑1 空]
张拉设备    [张拉1 空]
压浆设备    [压浆1 空]
龙门吊      [龙门吊1 空]
存梁台位    [存梁1 B32-001] [存梁2 空] ...
```
- 同类资源排在一起，整组按**施工工序顺序**从上到下（钢筋区→台座/模板→浇筑→张拉→压浆→龙门吊→存梁区）；
- 空框=灰底+单位名；占用框=**每片梁独立颜色**（20 色调色板循环，B32-100 红、B32-101 绿…）+ `单位号 梁号`；有排队的资源行亮琥珀底；
- 该版式只用占用/等待记录，**`--no-detail` 下也能出图**。

**甘特版式（`--gif-style gantt`）**：保留原"梁工序演进 + 资源通道"动画（需 `collect_detail=True`）。

```bash
python -m beamyard.main run --animate --gif-style gantt --out results/   # → sim_gantt.gif
```

参数：`--gif-fps`(3，默认慢放；快看用 6~12)、`--gif-frames`(180)、`--gif-dpi`(92)；gantt 版另有 `--gif-max-beams`(60)。
帧数越高越细腻但内存越大（Pillow 全帧驻留，180 帧 ≈ 数百 MB 峰值），
预览用 60~120，展示用 180~300。搭配架梁计划看存梁缓冲最直观：

**利用率随时间变化曲线**（补充报表里"全程平均利用率"）：

```bash
python -m beamyard.main run --util-curve --out results/
# → results/utilization_curve.png：每个资源一个子图（小图阵列），每条线 = 该资源
#   瞬时占用数/容量(0~100%)，横轴=小时，灰色虚线=全程平均利用率（与报表一致）。
#   注意：纵轴已按容量归一化——容量 2 的钢筋加工区是「一条线」（占用台数÷2），
#   不是两条。
```
`--install-start 240 --install-per-day 1 --animate --gif-frames 300`
（会看到存梁框逐帧填满、再随架梁放行逐框腾空）。

## 过程事件日志（供游戏引擎渲染）

要让 Unity/Unreal/WebGL 等**游戏引擎渲染整个施工过程**，导出结构化事件流：

```bash
python -m beamyard.main run --config config/demo_ring/base.toml -r 1 \
    --export-trace results/demo_ring/trace.json --out results/demo_ring/
```

`trace.json` 结构：

```json
{
  "meta": {
    "horizon_h": 960.0, "version": 5, "time_unit": "hour", "seed": 42,
    "beams":    [{"id":"B32-001","type":"B32","install_h":960.0}, ...],
    "resources":{"bed":{"cap":2,"label":"制梁台座"}, "gantry1":{"cap":1,...}, ...},
    "tracks":   {"ring":{"kind":"ring","positions":["rebar","bed",...],"edges":{"rebar-bed":150,...}}},
    "movers":   {"gantry1":{"track":"ring","start":"rebar","speed_mps":0.5}},
    "mover_stats":{"gantry1":{"moves":13,"meters":2870,"hours":1.6}}
  },
  "events": [
    {"t":0,   "type":"beam_step_start","beam":"B32-001","step":"bind_top"},
    {"t":0,   "type":"occ_acquire","resource":"rebar_crew","beam":"B32-001"},
    {"t":960.0,"type":"beam_shipped","beam":"B32-001"},
    ...   // 按 t 升序
  ]
}
```

事件类型：`beam_step_start/end`（梁进出工序，含 `move@空驶` 空驶腿）、`occ_acquire/release`
（资源被占用/释放，含轨道段 `ring:A-B`）、`wait_queued/served`（排队）、`beam_produced/shipped`
（产成/装车）、`load_created/placed/attached/detached/consumed`（多产出物的创建/落位/上车/下车/并入）。
trace 版本 **v7**；v7 之前的 trace 缺 `load_created/load_consumed` 与 `meta.artifacts`，回放会拒绝，
需要重新导出。

### trace 自检

回放叠位（同一工位上同时出现两片梁）可以在导出后直接查：

```bash
python -m beamyard.main check-trace results/demo_ring/trace.json --max 20
```

规则：

1. **资源超容**：同一资源并发占用数 > `meta.resources[key].cap`；
2. **工位叠梁**：同一轨道节点上同时有两片**不同梁**的荷载（整梁或子骨架都算）；
3. **载体叠梁**：同一台台座/龙门吊同时挂着两片不同梁。

例外：存梁位等容量 > 1 的节点按 `cap` 放行（例如存梁位配 2 = 能放两层）；
0 时长占用/落位忽略；`beam_shipped` 之后该梁不再占节点。发现违规时命令退出码为 1，
可直接进 CI。节点容量取 `meta.resources[node].cap`，没有同名资源时按 1。

**给游戏引擎的建议**：用 `meta` 建场景（资源按 `cap` 布摊、龙门吊按 `tracks/movers` 摆位），
沿时间轴回放 `events`——`occ_acquire/release` 驱动资源/龙门吊轨道段占用，`beam_step` 驱动
工序进度条，`occ` 事件的 `ring:A-B` 段可让龙门吊沿轨道几何插值移动轨迹。

## 输出指标

- 每资源：利用率、作业数、平均/最大/p95 等待、时间平均队长、峰值队长；
- 场景：makespan 的 n / mean / sd / 95% CI（n<30 用 t 分布）/ p10/p50/p90 / 按期率；
- 瓶颈 Top3（利用率降序，同利用率按平均等待）；
- **方案总评**（`report.txt` 顶部 + `report.json.evaluation`）：等级 A/B/C/D、
  关键指标、卡点（产能卡点 / 等待热点 / 被堵卡点）、阻塞链、风险与建议；
- 逐梁：产成(移梁完) / 装车 / 流水天数 / 是否逾期。

卡点不只看“利用率最高”：`beamyard/evaluate.py` 还会从首轮 `waits/occupancy`
算“等待 S 时仍占着 R”的阻塞链。xx 实测顶/底板胎架等待 17,824h，但其中
27,664h 是等 `form4` 时仍占着胎架 —— 根因在模板/养护，不在胎架本身。
回放页的「总评…」弹窗和试运行成功 toast 读同一份 `evaluation`，不在前端重算。

`report.json` 每结果里的 `evaluation` 字段：

```text
grade / grade_label / headline
metrics         完工、月产、计划/产出、架梁满足率、按期率、逾期、存梁峰值、复现
bottlenecks     资源、可读名、kinds(capacity/wait/blocked)、利用率、等待、队长、被谁堵
blocking_links  等 S 时仍占着 R 的时长（首轮复现）
lines           各线计划/产出/月产/首要卡点
risks           未使用资源、无需求产线、逾期、存梁满、复现不足...
suggestions     方向性建议
```

## 验证

`python -m beamyard.main selfcheck` 不依赖 pytest，直接验证三件事：

- **C1** 单梁常数节拍：makespan == 各工序节拍之和；
- **C2** 正常配置下资源并发占用峰值 ≤ 容量（聚合时自动断言，违规抛 `OverCapacityError`）；
- **C5** 极端压力配置（1 台座 / 1 存梁位 / 1 龙门吊 / 不装车）触发 watchdog 而非挂死。

完整 pytest 套件（C3 甘特图目测、C4 确定性、C6 单调性、C7 聚合健全性、C8 利用率自查、
`tests/test_dispatch.py` 派工规则：fcfs 兼容/edd 紧急优先·平局·确定性/edd+可靠性/TOML 往返）见本仓库
`tests/`。