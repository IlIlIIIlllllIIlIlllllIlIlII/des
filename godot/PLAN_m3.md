# 计划：M3「AI 对话定工艺并生成配置 + 试运行」（可切换 Anthropic / OpenAI 兼容）

> **文档状态（2026-11-22 标注）：✅ 已完成（逻辑核 + 界面）。本文转为历史设计与实施记录。**
> 当前"还有什么没做"以 `TODO.md` 为准；当前代码状态以 `DEVELOPMENT.md` 为准。
> 下面保留当时的计划、提示词验证数据与实测数字，供追溯；文档索引见 `godot/PLANS.md`。
>
> ~~**状态：未开工。**~~（开写时的原始标记，保留供追溯）
> 第一步是**零代码的提示词验证**（见 §5 Step 0），
> **验证结果出来之前不要写任何代码** —— 它的结论直接决定 `prompt_builder` 的形状。
> 本文件写给冷启动的执行者：每条事实带 `file:line` 或实测数字，不必重新推导。
> 做完请把结论并入 `TODO.md` 并删掉本文件（沿用 `PLAN_m3_base.md` 的做法）。
>
> **⚠ 2026-09-17 架构调整（第 1 轮提示词验证的结论）：AI 只出「工序链」。**
> 细节与理由见 **§13** —— 读 §5~§9 之前先读它，否则会照着已被推翻的设计做。
> 一句话：`scenario.toml` / `demand.toml` 由程序生成，`process.toml` 里的
> `[tracks]` / `[movers]` / `[mover_pools]` 也由程序拼；**AI 只交 `[[routes]]` + `[[parallel]]`**。
>
> **⚠ 2026-09-17 UI 推迟（用户决定）：先把「逻辑核」做完，界面留到统一 UI 规划。**
> 细节见 **§15** —— 它改掉了 §5 的 Step 1/7 与执行顺序。

---

## 1. 为什么要做 / 现状

**M3 是 Godot 前端三大功能里唯一没落地的一块**：

- `godot/scenes/main/main.gd:29,36` 是两个 toast 占位（"M3 开发中"）；
- `godot/scripts/claude/` 下**只有** `config_fallback.gd`（确定性兜底生成器，不调 API）；
- 全仓库**没有任何** `HTTPRequest` / `OS.execute`；
- `claude_client.gd` / `prompt_builder.gd` / `scripts/sim/run_job.gd` /
  `scenes/generate/` / `scenes/settings/` **都不存在**。

**触发本计划的事**：用户明确"**不一定用 Claude**"，而现有设计（`DEVELOPMENT.md` §5，352-413 行）
**整节写死 Anthropic** —— 请求形状、`x-api-key`/`anthropic-version` 头、体里的
`cache_control`/`thinking`/`output_config`、错误码、默认模型；§9 风险表同样写死。
`autoload/key_store.gd` 也写死三处：配置节名 `[anthropic]`(:22,:30)、key 前缀 `sk-ant-`(:38)、
默认模型 `claude-opus-4-8`(:6)。

**目标**：做成**可切换两类接口**的完整件 ——
① Anthropic 原生 Messages API；② **OpenAI 兼容**（`base_url` + `model` + Bearer key，
覆盖 DeepSeek / Qwen / Kimi / 本地 vLLM / Ollama）。**不是二选一。**

---

## 2. 已经具备的地基（直接复用，不要重造）

| 资产 | 位置 | 说明 |
|---|---|---|
| 配置 schema（system prompt 正文） | `godot/resources/docs/config_schema.md`（289 行） | **已是厂商中立**：无"你是 Claude"、无专属参数；含输出协议（恰好三段围栏）、三段 TOML 逐字语法、引擎新语义（`at`/`to_bound`/`occupy`/`from_bound`/`bind`/`release_bound`/`release_slot`/`parallel`/`path` 轨）、按位建模约定、末尾自检清单。**原样复用。** |
| 布局硬约束文本 | `AppState.hard_constraints_text()`（`autoload/app_state.gd:39`） | 含资源键+数量（**顺序=全局锁序**）、轨道节点+边长、移动体、移动体池、站点 id→类型、需求行。**目前无调用方**，就是给 M3 的。 |
| ↑ 的**同源性** | `app_state.gd:59` 调 `ConfigFallback.scenario_params()` | 提示词里的数字与"确定性覆盖者"落盘的值**走同一段代码**，不会漂开。**这条必须保住**（曾经用 `scenario_overrides()` 试过，它给 `storage_capacity = 4` 而生成器写 `0` + 按位 `resources.sto1..4 = 1`）。 |
| 兜底生成器 | `scripts/claude/config_fallback.gd` | `build()` 返回 `{scenario,process,demand,warnings,errors}`，`errors` 来自 `TomlWriter.validate_runconfig`；`build_and_save()` 在 errors 非空时**不建目录不写盘**。`scenario_params()` 是给 prompt 侧的公开包装。 |
| staging 目录 | `scripts/sim/paths.gd` 的 `staging_dir(name)` = `results/<name>/stage/` | `results/` 已 gitignored |
| 任务轮询骨架 | `autoload/jobs.gd`（`submit()` + `job_finished`） | **缺 `wait_to_finish()`，会漏线程** —— 见 §5 决定 2 |
| 后端 | `beamyard/*.py` | **零厂商耦合，本轮一行不改** |

---

## 3. 核心设计决定（三条，其余都从它们推出来）

### 决定 1 · 方言层与传输层分开；方言是**纯函数**，可无网单测

`scripts/claude/chat_client.gd`（`class_name ChatClient`）定义归一化契约，
两个实现 `anthropic_client.gd` / `openai_compat_client.gd`，
选型放 `provider_presets.gd`（**不**在各处散 `match provider`）。

```
ChatRequest: { system_blocks: Array, messages: Array, max_tokens: int, effort: String }
ChatResult:  { ok, text, stop("ok"|"truncated"|"refused"|"other"),
               usage:{in,out,cache_read,cache_write},
               error:{status,kind,message,raw}, raw_body }
```

`provider_id()` / `requires_api_key()` / `supports_prompt_cache()` / `supports_thinking()` /
`endpoint()` / `headers()` / `build_body()` / `parse_response()`。
**调用点按能力分支，不按厂商名分支。**

| 能力 | Anthropic | OpenAI 兼容 | 拿不到时怎么办 |
|---|---|---|---|
| system | 顶层 `system`（block 数组） | `messages[0].role=="system"` | 适配器内转，调用点无感 |
| 认证 | `x-api-key` + `anthropic-version` | `Authorization: Bearer`；**key 为空时整个头都不发**（Ollama 拒空 Bearer） | 适配器 |
| 提示缓存 | `cache_control` 显式断点 | 无此参数（DeepSeek/Kimi/Qwen 是**服务端自动前缀缓存**） | **整段丢弃该字段**；`supports_prompt_cache()=false`；UI 明写"该厂商为服务端自动缓存"，并**显示 `usage.cache_read`** —— 丢的是优化不是语义，且**看得见**，不算静默降级 |
| 思考/effort | `thinking` + `output_config.effort` | 无对应 | 不传；UI 置灰并注明 |
| 采样参数 | **一律不传**（Opus 4.8 / Sonnet 5 传了 400） | 可传 | **两家都不传** —— 免得"换个厂商答案风格突变" |
| 停止原因 | `stop_reason` | `finish_reason` | 归一成四态枚举，UI 只认枚举 |
| 错误体 | `{"error":{"type","message"}}` | `{"error":{"message","type","code"}}` | 各自解析；`raw` 原样留着供一键修复 |
| usage | `input_tokens`/`output_tokens`/`cache_*_input_tokens` | `prompt_tokens`/`completion_tokens`（部分含 `prompt_cache_hit_tokens`） | 归一化后**必须在 UI 显示** |

system 拆**两段**（schema 恒定 / 布局约束随方案变），各自打断点 —— 改布局只失效第二段。

> ⚠ **Anthropic 那侧的具体参数（模型 id、`thinking`/`output_config` 的写法、
> `cache_control` 的最小 token 门槛）实施前用 `claude-api` skill 核对一遍，
> 不要照抄 `DEVELOPMENT.md` §5.4** —— 那节可能已过期（它现在就与仓库其它部分不同步）。

### 决定 2 · 传输用 `HTTPClient` + `Thread`（**不要** `HTTPRequest`）

`HTTPRequest` 是 `Node`，`request()` 由 SceneTree 的 `_process` 驱动、完成信号回到主循环 ——
**在工作线程里调它不受支持**（症状：静默挂起、或信号永不触发）。
`HTTPClient` 是 `RefCounted`、无 SceneTree 依赖，
`connect_to_host → poll → read_response_body_chunk` 才是线程里的正规写法。

配套（**已核实 `jobs.gd` 没有这一步**）：
- `Jobs` 在 emit `job_finished` 后调 `job.join()`（= `Thread.wait_to_finish()`），
  否则引擎漏线程并在退出时报 warning；
- **永不 `kill()` 线程**：取消 = Mutex 保护的 bool + `HTTPClient.close()`；
- 超时（默认 180s）由主线程自己掐表，**`超时` 与 `网络错误` 分开报**；
- 本地 `http://localhost` 直连；远端 `https` 用 `TLSOptions.client()`（**不用 `client_unsafe()`**）；
- 无忙等：`poll()` 循环 + `OS.delay_msec(5~10)`；
- **只有完整回复才写 staging** —— 取消/截断的一轮绝不落半份配置。

### 决定 3 · 落盘前**三道闸**，各管一段，互不替代

**闸一 · 后端解析闸（语义权威）**
`TomlWriter.validate_runconfig`（`scripts/io/toml_writer.gd:600`）**对 AI 的文本完全用不上** ——
它吃的是 `RunConfig` 对象；要让它吃文本，就得在前端再写一个 TOML→对象解析器，
那就是"第二份会漂开的解析器"。正确做法是把三条路径交给**后端自己的解析器**
（`beamyard/config.py:505` `from_toml_split`）：

```bash
python -c "import os,sys; root=r'<REPO>'; os.chdir(root); sys.path.insert(0, root);
           from beamyard.config import RunConfig;
           RunConfig.from_toml_split(scenario_path=r'<stage>\scenario.toml',
             process_path=r'<stage>\process.toml', demand_path=r'<stage>\demand.toml');
           print('PARSE_OK')"
```
`PARSE_OK` + exit 0 = 过；否则 stderr 上就是后端异常原文，**原样**进一键修复消息。
覆盖 `StepDef.__post_init__` / `TrackDef` / `MoverDef` / `_parse_*` 全套规则，
~0.2 秒，**无需 `working_directory`**。

**闸二 · 布局硬约束扫描（行级、fail-closed）**
只扫"不许改"的那一半（容量 / `resources.*` / 轨道 `positions`+`edges` / movers / pools / demand 行），
基准取 `ConfigFallback.build(layout)` 的三份文本（**与确定性生成器同源**）。
行比对用**一份共享的**归一化实现（新建 `toml_lint.gd`；
`godot/tests/test_toml_writer.gd:154` 已有同形状的私有实现 `_normalize_blocks`，
**抽出来共享，免得两边漂开**）。报告 `MISSING` / `CHANGED(旧→新)` / `EXTRA`；
**归不了类的行进 `UNRECOGNIZED` 并报出** —— 解析不了的行绝不能算过。
**它从不改写任何东西**：用户要么把差异发给 AI 修，要么显式勾"我确认接受这些差异"
（落 `acknowledged_constraints.txt`，进 `generated.json` 溯源）。

**闸三 · 试运行后置不变量（后端侧，可选）**
`tests/test_no_floating.py`（"梁不悬空"）正是 exit 0 **结构上抓不到**的那类错。
**不在 GDScript 里重写**；结果面板显示 makespan + trace 的 `meta.version == 5`，
并**如实写明**：该测试文件若硬编码 `config/raceway_demo`，接上去属后端改动，不在本轮。

**"不做静默降级"落成可核对的规则**：① 没 Key / 解析失败 / 扫描失败 → **什么都不写**，
错误原文照显；② 兜底生成器**只在用户按那个按钮时**跑，产物面板标来源；
③ 接受扫描告警会留痕；④ 保存绝不静默覆盖同名产物；
⑤ 前端**不实现第二套 TOML 语义校验器**，语义权威只有 `from_toml_split`；
⑥ 取消/未完成的一轮不写 staging；⑦ trace 版本闸门照旧。

---

## 4. 改动清单

| 文件 | 动作 |
|---|---|
| `godot/autoload/key_store.gd` | 节名 `[anthropic]`→`[ai]`+`version=2`；新增 `provider`/`preset`/`base_url`/`proxy`/`effort`/`max_tokens`/`request_timeout_s`；`has_api_key()`（含写死的 `sk-ant-` 前缀判断）→ `has_credentials()`+`is_configured()`。**唯一写 key 的地方。** |
| `godot/autoload/jobs.gd` | 补 `join()`（漏线程） |
| `godot/autoload/app_state.gd` | `hard_constraints_text()` 是提示词的约束半边（**保住与 `ConfigFallback` 的同源**） |
| `godot/scripts/claude/`（新建） | `chat_client.gd` / `anthropic_client.gd` / `openai_compat_client.gd` / `provider_presets.gd` / `prompt_builder.gd` / `config_io.gd`（围栏提取）/ `scenario_scanner.gd` / `toml_lint.gd` |
| `godot/scripts/claude/config_fallback.gd` | **复用不动** |
| `godot/scripts/sim/`（新建） | `run_job.gd` / `parse_gate.gd`（`paths.gd` 复用） |
| `godot/scenes/settings/`（新建） | `SettingsDialog.tscn\|.gd` |
| `godot/scenes/generate/`（新建） | `GenerateDialog.tscn\|.gd` |
| `godot/scenes/main/main.gd:29,36` | 两个 toast 换成真模式 |
| `godot/scripts/io/toml_writer.gd` | **复用**其 `validate_runconfig`/`validate_route`（只对前端模型；AI 文本走闸一） |
| `godot/DEVELOPMENT.md` §5/§9/附录B | 改成厂商中立 |
| `beamyard/*.py` | **不动** |

**场景写法沿用仓库惯例**：`.tscn` 只有一个根节点 + 脚本，子控件全在 `_ready()` 里建
（现有 `Main` / `TraceViewer` / `LayoutEditor` 都这样）。

---

## 5. 步骤（每步可独立验收）

### Step 0 · 零代码提示词验证（**先做，不进任何代码**）

提示词已拼好，在 `results/m3_prompt/prompt.md`（含用法说明；system =
`config_schema.md` 原文 + 该布局的硬约束文本，后者单独导出在
`results/m3_prompt/layout_constraints.txt`）。

做法：选一个 OpenAI 兼容端点（DeepSeek 优先；本地 Ollama/vLLM 也能顺带验"无 Key 路径"），
**连跑 5~10 次**，逐次记录：

- 三段围栏是否**恰好**、标签是否**逐字**（`scenario.toml` / `process.toml` / `demand.toml`）；
- 把三段存下来跑闸一，`PARSE_OK` 过不过；
- 容量 / 轨道 / demand 有没有被改动（手工 diff 归一化后的容量段 = 扫描器的雏形）；
- 有没有 `acquire` 引用了 **`scenario.toml` 里没注册**的资源键；
- 有没有夹带说明文字破坏提取；有没有被挤断（`finish_reason == "length"`）。

按分数定 prompt 细节：缺围栏 → 在 user 轮重复协议；被截断 → 抬 `max_tokens`
或要求"围栏前不要解释"；编资源键 → 在约束块里再列一次合法键 + 写死
"未列出的键一律不许出现"。

**结论写进 `DEVELOPMENT.md` §5，替换掉写死 Anthropic 的文本。**

### Step 1 · KeyStore + 设置页
旧节**不静默迁移**（把 Anthropic 语义下填的 key 悄悄当通用 key 用，就是一次静默降级）——
检测到 `[anthropic]` 就提示"请重新填写"。新建 `provider_presets.gd` + `SettingsDialog`，
`main.gd:36` 的 toast 换成真场景。**本地预设允许空 key**，anthropic 空 key 拒绝保存。
`base_url` 在切换预设时**只在用户没手输过**才填默认值（`_base_url_touched` 标记），
否则一点预设就毁掉手输的地址。设置页显示 `user://` 的实际解析路径，
并**如实写明** `ConfigFile` 是明文存储（Godot 无系统钥匙串 API）。

### Step 2 · 方言层 + 无网单测
新建 `chat_client.gd` / `anthropic_client.gd` / `openai_compat_client.gd` /
`godot/tests/test_chat_clients.gd`。夹具断言两家请求体、错误解析、停止原因归一。

### Step 3 · 传输
新建 `chat_job.gd`；改 `jobs.gd` 补 `join()`。
验收：真跑一轮、取消能停、超时不误报、退出时**无漏线程 warning**。

### Step 4 · PromptBuilder
做成**静态 + 显式参数**（**静态函数里不碰 `AppState` autoload**，由调用方把
`hard_constraints_text()` 传进来 —— 与 `ConfigFallback` 同风格，且能 headless 测）。
`system_blocks()` / `first_user_message()` / `revision_message()` / `repair_message()`。
**没布局就拒绝出提示词**（`NO_LAYOUT` 状态，明说"请先在布局编辑器保存方案"）——
让模型在不知道节点名的情况下写 `process.toml`，必然编名字。
history 只存**散文**，正文永远在最新一条 user 消息里逐字带；裁到 8 条但
**永不留掉第一条 user 消息**；超阈值**明确拒绝发送**（不静默截断）。

### Step 5 · 归一化 + 扫描器
新建 `toml_lint.gd` / `scenario_scanner.gd` / `godot/tests/test_scanner.gd`。
验收：手工改坏一份（改一个容量、删一条边长、删一行 demand、编一个 `resources.foo`）
必须**恰好**报出四条；`ConfigFallback` 自己的产物必须**零 findings**。

### Step 6 · RunJob + 解析闸
新建 `scripts/sim/run_job.gd` / `parse_gate.gd`；`godot/tests/test_run_job.gd`。
命令**不依赖 `OS.execute(working_directory)`**（`DEVELOPMENT.md:401` 那句要改），
用 §3 的 `-c` 引导（已核实：`sys.argv[1:]` 正好落进 argparse）。
**验收判据不是 exit 0**，而是：exit 0 **且** `report.txt` 存在 **且**
`trace.json` 存在 **且** `meta.version == 5`。

### Step 7 · GenerateDialog
新建 `scenes/generate/GenerateDialog.{tscn,gd}` / `config_io.gd`（围栏提取），
`main.gd:29` 的 toast 换成真场景。
左栏对话 + 「**用布局兜底生成起点**」（`ConfigFallback.build_and_save` ——
无 Key、无网也能产出可跑的配置，**明标来源**）；
右栏三个**可编辑** `TextEdit` + 来源标注（`AI 第 N 版 / 兜底 / 手工编辑`）——
**staging 里的文本才是试运行的输入**，不是模型回复。
围栏提取容忍 `~~~` / 缩进 / 大小写 / 夹带说明；
**无标签的围栏不按位置猜**（猜错把 demand 塞进 scenario 就是"安静的错"），
要求用户点一次确认映射。

### Step 8 · 落盘 + 溯源
`config/<name>/` 写三份 TOML + `layout.json` 副本 + `generated.json`
（provider/preset/base_url/model/轮数/试运行结果/**是否未试运行就保存**/已确认的约束差异；
**绝不写 key**）。覆盖已有同名文件要二次确认并留 `.bak-<ts>`。

### Step 9 · 文档 + 回归
重写 `DEVELOPMENT.md` §5 为厂商中立（system 拼法、适配器契约、能力矩阵、三道闸），
§9 风险表与附录 B 命令同步；`TODO.md` 记账（已知限制：key 明文、`HTTPClient` 代理支持待核、
`test_no_floating` 未接）。跑全量前端测试（**逐个跑 + 加超时**，见 §6）。

---

## 6. 验收

**Step 0**：5~10 次生成，逐次记录"三段围栏齐否 / `PARSE_OK` 过否 / 约束有没有被动过 /
有没有编资源键"。

**Step 1**：设置页存 → **读回来重渲染**一致（防"存进去读不回来"）；
一个云端点 + 一个本地端点各测一次连接；本地空 key 可存、anthropic 空 key 拒存。

**Step 2/4/5**：headless 单测，各自打印 `XXX OK` 并以 0/1 退出：
`res://tests/test_chat_clients.gd`、`test_prompt_builder.gd`、`test_scanner.gd`。

**Step 6**：拿 `config/demo_ring` 跑解析闸 + 试运行，断言 exit 0 + `report.txt` + `trace.json` v5。

**Step 7/8（端到端人工）**：兜底起点 → 试运行 → 对话改一轮 → 一键修复 → 再试运行 →
确认落盘 → 检查 `config/<name>/generated.json` 存在且**不含 key**；
最后**脱离前端**再跑一次后端：
```bash
python -m beamyard.main run --scenario config/<name>/scenario.toml \
    --process config/<name>/process.toml --demand-file config/<name>/demand.toml \
    -r 1 --out results/<name> --export-trace results/<name>/trace.json
```

**全量回归（逐个跑 + 超时）**：`TODO.md` 第 8 条记着"解析错误会挂死不退出"，
所以**必须加超时**、且**不能写进复合命令**：
```bash
cd godot
for f in tests/test_*.gd; do
  timeout 120 godot --headless --path "$PWD" --script "res://$f" >/dev/null 2>&1 \
    && echo "OK   $f" || echo "FAIL $f"
done
```
跑之前先导出 trace，否则 `test_viewer.gd` 会打印 `VIEWER SKIP` 并 0 退出 ——
**看着像通过，其实什么都没跑**。

---

## 7. 风险表

| # | 风险 | 缓解 |
|---|---|---|
| 1 | **Godot 线程模型**：`HTTPRequest` 线程内不可用；漏 `wait_to_finish` | 用 `HTTPClient`+`Thread`；`Jobs` 补 `join()`；取消用标志位**不用 `kill()`** |
| 2 | **OpenAI 兼容端点形态不一**（`/v1` 带不带、`max_tokens` 改名、Ollama 拒空 Bearer） | 容忍尾 `/v1`；**有界且回报结果**的二次尝试；token 字段名留覆盖项；key 为空不发头；预设列表 |
| 3 | **模型输出不稳**（围栏缺失/标签错/夹带说明/被截断） | 提取容忍常见变体；**无标签不猜位置**；不完整绝不写 staging；原文照显供手工粘贴 |
| 4 | **长 prompt 成本与缓存** | 两段 system 各自打断点；history 只存散文；超阈值**明确拒绝**；**UI 显示 usage 与 cache 命中** |
| 5 | **没 Key / 网络不通 / 被墙** | 兜底起点完全离线且可跑；试运行只需 Python；默认 provider 设 `openai_compat` + 国内预设；预留代理设置；错误分 DNS/TLS/401/404/429/超时 |
| 6 | **exit 0 假绿灯** | 判据 = exit 0 **且** `report.txt` **且** trace v5；解析闸前置；扫描器守布局半边 |
| 7 | **前端长出第二个 TOML 解析器** | 语义只认 `from_toml_split`；扫描器只做行级、fail-closed、报 `UNRECOGNIZED` |
| 8 | **`OS.execute` 无 `working_directory`** | 用 `-c` 引导（`os.chdir` + `sys.path.insert`），已核实可行 |
| 9 | **Key 明文 / 误入仓库** | 只落 `user://`（树外）；UI 显示解析路径；`generated.json` 不含 key；写入点集中在 `key_store.gd` |
| 10 | **保存覆盖已有配置** | 二次确认 + `.bak-<ts>` + 溯源记录试运行状态 |

---

## 8. 明确不做（防范围蔓延）

- 不动 `beamyard/*.py`（后端零耦合）。
- 不新增 autoload（`ChatJob`/`RunJob` 走已有的 `Jobs`）；不动 `project.godot`。
- 不在前端写第二套 TOML 语义校验器。
- 不在 GDScript 里重写"梁不悬空"之类的不变量测试。
- 不做流式输出（v1 一次性返回；非流式 `max_tokens` 过大会有 HTTP 超时风险，
  上限按 `claude-api` skill 核对）。

---

## 9. 相关

- `godot/TODO.md` 第 14 条（切片 B：前端字段对齐 + 跨端字段闸门，已完成）
- `godot/DEVELOPMENT.md` §5（本节即 M3 的设计稿，Step 9 要把它改成厂商中立）
- 仓库两条老规矩：**不做静默降级**、**验收不能只看 exit 0**

---

## 10. 明确**推后**的项（2026-09-17 定）与"不返工"的前提

### 10.1 推后项：班组 / 设备容量的独立指定

**用户诉求**：钢筋班组、浇筑、张拉、压浆这些**不在布局画布上体现**的资源，
容量应当**单独指定**（如"2 个班组"），而不是被别的数量牵着走。

**现状（已核实，卡点全在前端）**：

- 后端**已经支持**：TOML 里写 `resources.rebar_crew = 2` 就够；`concrete_placers` /
  `tension_jacks` / `grout_machines` / `form_sets` 是内置字段。**没有任何校验或覆盖会拦它。**
- 前端挡住两处：
  1. `yard_layout.gd:227` 把 `resources.rebar_crew` **钉死** = 画布上"钢筋加工"站的个数，
     且**没有任何 UI 输入口** —— 班组是"人"，却被绑在"地点"的数量上；
  2. 浇筑/张拉/压浆/模板套数**有** SpinBox（`layout_editor.gd:1832-1843`），
     但调色板 `TEMPLATES`（`layout_editor.gd:9-18`）里**没有 `equipment` 站型**
     → 画布上放不出来，那组 SpinBox 等于够不着（只能预先手写 `layout.json`）。
- 台车模型下这四项默认 = 台车数（`config_fallback.gd:95-98`）。

**为什么可以推后、且不返工**：将来要改的只有三处 ——
`YardLayout`（加字段）、`scenario_overrides()`（指定值优先于派生）、编辑器（加面板），
**M3 一处都不碰**。唯一的接触点是**提示词里的资源数量**，而它取数自
`ConfigFallback.scenario_params()`（与落盘同源），所以那三处一改，**提示词自动跟上**。

> **⚠ 前提（M3 必须守住）**：**提示词里的资源数量只能从 `ConfigFallback` 取，
> 不许写死、不许另算一份。** 守住了，推后 = 零返工；守不住才会变成大范围返工。
> `AppState.hard_constraints_text()` 现在就是这么写的（`app_state.gd:59`）——
> **别在 `prompt_builder.gd` 里把这张表再重造一遍**。

**推后期间的代价**（如实记）：界面上表达不了"2 个班组"（只能手写 `layout.json` 或生成后手改）；
M3 对话里 AI 被告诉的也是派生值。**不影响 M3 的验收**（M3 验的是提示词与闭环，不是这一项）。

### 10.2 推后项要落进仓库

上面这些事实与前提**目前只在计划文件里**。开工第一件事是把它补成 `godot/TODO.md` 的一条 ——
**否则换个会话就丢了**（`PLAN_*` 会被删，TODO 才是长命的）。

---

## 11. 本轮开工前的未决事项

1. **Step 0 还没做**：提示词尚未验证（`results/m3_prompt/prompt.md` 已备好，等用户跑 5~10 次）。
   **验证结果出来之前不要写任何代码。**
2. **未提交的改动**：`容量口径统一（一个站 = 一个单位）` 已改完并验过 ——
   前端 18 个脚本全过、pytest 227 passed、**对台车模型零影响**
   （`scenario.toml` / `process.toml` 与改前逐字节一致）。共 13 个文件 + 本文件，**尚未提交**。
   详见 `godot/TODO.md` 第 15 条。
3. **`config/raceway_demo/layout.json` 的两处死数据**（`rebar: 2`、`jigs: 2`）仍会触发载入告警 ——
   "删键"（= 模型一直以来的实际行为）还是"真的再摆一个站"，是场地语义，得用户定。

---

## 13. ⚠ 架构调整：AI 只出「工序链」（2026-09-17，第 1 轮验证的结论）

### 13.1 为什么改

第 1 轮提示词验证（DeepSeek，三份 TOML 见 `results/m3_probe/run1_deepseek/`）暴露：

| | 结果 |
|---|---|
| **布局那一半** | ✅ 逐字正确（4 条轨道的 `positions` + **每条 `edges` 数值**、movers、池、四批 demand、按位资源键） |
| **高级语义** | ✅ 8 种字段（`at`/`to_bound`/`from_bound`/`bind`/`occupy`/`release_slot`/`release_bound`/`wait_until`）语法与组合**全对** |
| **工序链的语义** | ❌ 4 处错，**全在工序链里** |

四处的根因是**同一个误解** + 两处"没想到"：

1. **`release` 列了本步新拿的资源**（`rebar_bind` 的 `rebar_crew`；`pour`/`tension`/`grout` 的三个设备）
   → 静态 `ModelConfigError: release X 但并未持有`（`model.py:552-556`：
   **`release` 只能列"进入本步之前就已持有"的**）；
2. **`hold` 用错**（把"用完就还"写成 `hold` = 跨步永久保留）→ **运行期死锁**：
   3 个浇筑工位被 3 片梁永久占住，watchdog 在 t=9800h 触发。
   **① ② 是同一个误解**：模型把 `hold`/`release` 当成"本步占用/本步归还"；
3. **`bed` 拿得早**（塞进 `rebar_bind` 而非另起一步）→ 是真实差异，**但不是** 40 天的原因
   （我一度这样判断，把 `mount_pallet` 加回去后**仍是 40 天**，推翻了自己）。
   用 trace 逐梁对时间线后确认：AI 版 B32-001 在 **97.6h** 就到存梁，**比手写版的 135.5h 还快**；
4. **`xfer_car_head/tail` 完全没进链** —— 约束文本只给了数量、没给用途，模型就忘了用；
5. **⭐ 移梁那步没叫 `move`**（AI 起名 `to_storage`）→ **这才是 40 天的真正原因**：
   `model.py:762-773` ——
   ```python
   if step.name == "move":
       produce_time = t_end          # 产成时刻 = 名为 "move" 的那一步结束的时刻
   ...
   if produce_time is None:
       produce_time = ship_time      # 链里没有叫 "move" 的步 → 产成 = 装车时刻
   ```
   于是 8 片梁的"产成"全塌成各自的**装车时刻**（240.2/480.2/720.1/960.0…）→
   makespan（`completion_event='storage'`）= **960h = 40 天**、架梁满足率 **0%**。
   **实测对照**（同一份配置只改这一个步名）：
   | | 产成时刻（8 片） | makespan | 架梁满足率 |
   |---|---|---|---|
   | 步名 `to_storage`（AI） | 240.2 / 240.3 / 480.2 / 480.2 / 720.1 / 720.1 / 960.0 / 960.1 | **40.00 天** | **0%** |
   | ↑ **只把步名改成 `move`**，其它一字不动 | ~135 / 154 / … / 480 | **20.03 天** | **100%** |
   | 手写基准（步名 `move`） | 135.5 / 153.8 / 167.8 / 256.1 / 275.7 / 289.4 / 480.3 / 480.5 | **20.02 天** | 100% |

   ⇒ **AI 的工序链本体是对的**：三处最小修复（`release`/`hold` 各一处 + 这个步名）之后，
   20.03 天 vs 基准 20.02 天 —— 几乎完全一致。**它错的全是"我们引擎的隐藏约定"，不是工艺能力。**

   **而 README 里只有一句**：`name = 'move'  # 移梁入存梁区建议名 'move'（产成口径约定）`
   —— 一个"**建议**"，实际是**承重墙**：改个名，产成口径整个塌掉，**而且不报错**
   （exit 0、报表出得来、数字全错 —— 教科书级的假绿灯）。

   > **这是本轮最有价值的发现**，而且它是**后端**的问题，不是提示词能根治的：
   > **引擎把语义挂在"步名字符串"上**。`StepDef` 里没有"这一步是入存梁"的显式字段，
   > 只能靠名字猜。这与仓库一贯的原则相反（**引擎知道的事实就别靠约定/反推**）。
   > 建议（另开一片，不在 M3 内）：给 `StepDef` 加显式字段（如 `produces = true`），
   > 老的 `name == "move"` 保留为兼容路径 + 一条"两者都没给"的告警。
   > **M3 里先靠提示词兜住**（见 §13.7 第 3 条）。

而 scenario/demand 那两份**全是"抄"**（逐字来自布局硬约束）：抄对了不加分，抄错了扣分。
`completion_event = 'ship'`、`name = 'precast_beam_yard_3line'` 是模型**没有依据的瞎猜**。

**结论：确定的东西不该交给模型。** 这比反复修提示词更根本。

### 13.2 新分工

| 产出 | 谁 | 依据 |
|---|---|---|
| `demand.toml` | **程序** | 逐字来自 `layout.demand` |
| `scenario.toml` 的容量/资源键/统计参数 | **程序** | `ConfigFallback.scenario_params()`（已与落盘同源） |
| `scenario.toml` 的 3 个方案级参数 | **用户**（界面选） | 见 13.3 —— 布局给不了，AI 更给不了 |
| `process.toml` 的 `[tracks]` / `[movers]` / `[mover_pools]` | **程序** | 全由布局推导（`write_process` 本来就是分块拼的） |
| `process.toml` 的 `[[routes]]` / `[[parallel]]` | **AI** | **唯一真正需要工艺知识的地方** |

### 13.3 三个"布局给不了"的参数（进界面，别问 AI）

| 参数 | 含义 | 默认 |
|---|---|---|
| `completion_event` | 完工口径：`storage`(移梁完成) / `ship`(装车完成) | `storage` |
| `dispatch` | 派工规则：`fcfs` / `edd` | `fcfs` |
| `reliability` | 设备故障 {资源键: [MTBF, MTTR]}，空=不启用 | `{}` |

放 `GenerateDialog`（或方案设置），与工艺无关，属"方案选择"。

### 13.4 这么改买到什么

1. **出错面从"三份文件"缩到"一段工序链"**：本次的 4 处错全在链里，
   而 scenario/demand 那类错（`completion_event`、`name` 瞎猜）**整类消失**；
2. **闸二基本退休**：AI 的文本里**不可能**出现容量/需求/轨道行，
   "它有没有偷偷改布局"这个问题从根上没了。剩下要守的只有一条
   （见 13.5 的"禁止节"检查）；节点名/资源键/锁序/环路**后端建引擎时本来就会报**；
3. **提示词更短**：注意力集中在难的地方，省 token；
4. **"假绿灯"风险大降**：确定的那半不再经过模型。

### 13.5 对原计划各步的影响（**这些是覆盖，不是补充**）

| 原步骤 | 怎么变 |
|---|---|
| **Step 0**（提示词验证） | **协议要改，然后重跑**：system 里删掉 scenario/demand 的语法说明、输出协议改成"**恰好一段围栏 `process.toml`，只含 `[[routes]]`+`[[parallel]]`**"；并在提示里写死 §13.7 那两条。`results/m3_prompt/{system,user}.md` 要重出 |
| **Step 4**（PromptBuilder） | system 仍 = 瘦身后的 schema + 硬约束（约束**照旧从 `ConfigFallback` 取**，别另算）；新增"**禁止节**"约束文本：*不要输出 `[tracks.*]`/`[movers.*]`/`[mover_pools.*]`，那些由程序补* |
| **Step 5**（扫描器） | **大幅缩减**：不扫容量/需求行。只保留一条 fail-closed 的行级检查 —— **AI 文本里不得出现布局专属的节**（`^\[tracks`、`^\[movers`、`^\[mover_pools`）→ 出现即拒 |
| **Step 6**（RunJob/解析闸） | 不变。但**拼装后的**完整文本才是试运行输入（见 13.6） |
| **Step 7**（GenerateDialog） | 右栏从"三个可编辑 TextEdit"改成"**一个可编辑工序链 + 两个只读的程序产出**"（并标来源）；新增 13.3 的三个方案级控件 |
| **Step 8**（落盘） | 不变；`generated.json` 里多记一条"AI 只写了工序链"及那些方案级参数 |
| **Step 1/2/3**（KeyStore/方言/传输） | **不变**（与本次调整无关） |
| **Step 9**（文档） | 重写 `DEVELOPMENT.md` §5 时按新分工写；`config_schema.md` 要瘦身（删掉模型不再写的那两节语法，保留"你会看到这些值、但不用你写"） |

### 13.6 拼装管线（新增的一步，必须写清楚）

```
AI 的工序链文本（[[routes]] + [[parallel]]）
        +
程序生成的 [tracks]/[movers]/[mover_pools]（TomlWriter.write_process 的分块）
        ↓ 拼成完整的 process.toml（= staging 的 process.toml = 试运行与落盘的输入）
```

**拼装必须 fail-closed**：先检查 AI 文本里有没有"禁止节"（13.5 那条），有就拒绝拼装、
原文照显。**不做静默剥离**（静默剥离 = 静默降级）。

**为什么不解析 AI 的文本再走前端模型**：前端没有 TOML reader（`PLAN_m3_base.md` §5.2 定的），
写一个就等于造"第二份会漂开的解析器"。所以走**文本拼装 + 一条节级检查**。

### 13.7 提示词必须补硬的两条（本轮实测出来的）

1. **`hold` / `release` 的反例**（模型犯的正是"直觉上对"的错）：

   ```
   ❌ 本步拿、本步还想还 → acquire=[X] hold=[X] release=[X]
      （错两处：hold 会让它永不释放 → 死锁；release 会报"并未持有"）
   ✅ 本步拿、用完就还   → acquire=[X]              # 什么也不写，本步结束自动归还
   ✅ 本步拿、后面还要用 → acquire=[X] hold=[X]     # 并且后面某步必须 release=[X]
   ```
   **根因**：引擎的 `hold` = "本步新拿且**要跨步保留**"；不写 `hold` 的**自动归还**；
   `release` 只列**进入本步前已持有**的。这套约定是我们定义的，**不是常识**。

2. **每个资源键一句用途**：`xfer_car_head/tail` 只给了数量，模型就没用它。
   约束文本里要写"端头横移台车：**换线时占用，链里必须有步骤占用它**"这类话。

3. **⭐ 步名硬约定：移梁入存梁区那一步必须叫 `move`**（不能叫 `to_storage` / `move_to_storage` 之类）。
   理由见 §13.1 第 5 条 —— 产成口径挂在这个名字上，而 `README.md` 只说"建议名"。
   **提示词里要写成硬要求**，并给一句"为什么"（否则模型会按语义取名，这本来是好习惯）：
   > 把梁送进存梁区的那一步**必须**命名 `move`（引擎按这个步名判定"产成时刻"；
   > 起别的名字不会报错，但产成/makespan/架梁满足率会全错）。

### 13.8 可选：确定性的"规范化"（第二优先，别抢在提示词前面）

`release` 里出现本步 `acquire` 的资源，是**有确定答案的变换**（删掉该键）。
做法是行级扫描 `[[routes.*]]` 块内的 `acquire=`/`release=`（与 13.5 的节级检查同性质，
**不需要写完整 TOML reader**）。

但**先做 13.7 的提示词修正**：能靠提示词解决就别加规范化代码。
只有改完提示词成功率仍低，才上这一条（且必须**报告改了什么**，不静默改）。

### 13.9 关于"是不是模型能力问题"

**判断：不是。** 三条理由：① 错误**集中在同一处语义约定**上，不是散乱的能力不足；
② 更难的部分（布局半边逐字不动、8 种字段的语法组合）反而全对；③ 领域约定本就该由提示词负责。

**真要区分**，判据是：**同一份提示词换个更强的模型再跑** —— 也犯同一个错 = 提示词的锅；
对了 = 能力/规模问题，那时才谈换模型或拆任务（§13.8 是"用程序补能力"的那条路）。

---

## 14. 提示词验证 · 第 2 轮（DeepSeek，2026-09-17）—— **通过**

**改了什么**：§13.5 的协议（只出工序链）+ §13.7 的三条硬约定，落进 `config_schema.md`
与 `hard_constraints_text()`，重出 `results/m3_prompt/{system,user}.md`。

**结果（5 次取样，跑法见下）**：

| | 第 1 轮 | **第 2 轮** |
|---|---|---|
| 跑通（闸一 + 真跑） | 0/1 | **4/5（80%）** |
| 移梁步叫 `move` | ✗ `to_storage` | **5/5 ✓** |
| `hold` 误用（→ 死锁） | ✗ | **5/5 无** |
| `xfer_car_head/tail` 用上 | ✗ 全没用 | **5/5 用上** |
| makespan | 40 天（假） | **20.03 天**（基准 20.02） |
| 架梁满足率 | 0% | **100%** |

**第 1 轮那三处坑全部消失** —— 提示词改对了。

**唯一失败（1/5）是另一类**：`place_storage` 写了 `release = ['bed']`，
但**全链没有任何一步 `acquire bed`** → `ModelConfigError: release bed 但并未持有`。
不是"理解错语义"，是**漏了一步**。错误信息精确，正是 M3「一键修复」该管的事。

**顺带观察到的一种"合法但不优"写法**（2/5）：在 `rebar_bind` 一步里
把 `bed/浇筑/张拉/压浆` **全部 acquire**、再在各自那一步 `release`（"占用前移"）。
锁序递增、检查全过、makespan 也没变（本布局瓶颈是台座/台车）——
但它提前占住了设备，换布局可能要吃亏。**暂不改提示词**，先记着。

**跑法**（供复现）：`results/m3_probe/gen/` 是程序那半（`gen_fallback.gd` 产出）；
每份 AI 输出取其 `[[routes]]` 段 + `gen/process.toml` 里 `[tracks.]` 起的那半拼成完整 process.toml，
再喂 `RunConfig.from_toml_split` + `SimulationEngine` + `python -m beamyard.main run`。

---

## 15. UI 推迟：先做「逻辑核」，界面留到统一 UI 规划（2026-09-17 用户决定）

**决定**：M3 的**界面部分暂不做**，先把整个项目**跑通**；之后对前端 UI 做一次**统一规划**
（布局编辑器 / 生成对话框 / 设置页 / 回放 四块一起定风格与信息架构）。

**理由**：M3 的价值在**闭环跑通**（对话 → 出工序链 → 拼装 → 解析闸 → 试运行 → 落盘），
不在界面。现在按"能看"的标准做一版界面，等统一规划时大概率要重做。

### 15.1 拆两层

| | 内容 | 现在做吗 |
|---|---|---|
| **逻辑核** | `KeyStore` 的**字段与读写**、`ProviderPresets`、方言层（`ChatClient` 两家）、传输（`ChatJob`）、`PromptBuilder`、拼装 + 节级闸、`RunJob` + 解析闸、**对话闭环状态机**（`GenerateSession`：历史裁剪 / 修订消息 / 一键修复消息构造 / staging 写入 / 落盘与溯源） | ✅ **现在做** |
| **外壳** | `SettingsDialog`、`GenerateDialog` 的**界面部分**（左右栏、气泡、按钮、结果面板、方案级控件） |  **推迟** |

**关键**：原 Step 7 里的**非界面逻辑**要**先抽出来**（`GenerateSession` 之类），
别把它写进 `_ready()` 里 —— 否则将来套界面时逻辑和界面绑死，等于重做。

### 15.2 执行顺序（改掉 §5 的 1→9）

| 新序 | 做什么 | 依赖 |
|---|---|---|
| **A** | `KeyStore` 字段改造 + `ProviderPresets`（**不含设置页**） | — |
| **B** | 方言层两家 + `tests/test_chat_clients.gd`（纯函数，无网可测） | — |
| **C** | 传输 `ChatJob`（`HTTPClient`+`Thread`）+ `Jobs` 补 `join()` | B |
| **D** | `PromptBuilder`（schema + 硬约束 + 禁止节） | — |
| **E** | 拼装 + 节级闸（AI 的 routes + 程序的 tracks/movers） | — |
| **F** | `RunJob` + 解析闸（判据 = exit 0 且 report.txt 且 trace v5） | — |
| **G** | **对话闭环状态机**（`GenerateSession`）：多轮历史、修订消息、一键修复、staging、落盘+溯源 | B/C/D/E/F |
| **H** | **headless 验收脚本**：一条命令跑完 A~G 的端到端 | G |
| **I** | UI（设置页 + 生成对话框）—— **合并进统一 UI 规划那一轮** | — |

### 15.3 验收怎么变（**这一步现在就要想清楚**）

没有界面，端到端靠 **headless 驱动脚本**（沿用 `tests/gen_fallback.gd` 的形态）：
读一个 JSON 任务描述（布局路径 / 工艺描述 / provider / 模型）→ 跑一轮生成 → 拼装 →
解析闸 → 试运行 → 打印结果（含 `PARSE_OK` / exit code / makespan / trace 版本）→ 落盘。

这样 §5/§7 那两条"端到端人工验收"**不需要界面也能做**，且能进 `tests/` 变成回归。

### 15.4 现在就要守住的约束（**便宜在现在、贵在以后**）

**逻辑核必须把"状态"暴露成可读的**（信号 / 状态字段 / 回调），别把状态只体现在控件上。将来界面要显示的是：
进度（在第几轮 / 在等哪个请求）、取消、错误分类（DNS/TLS/401/404/429/超时）、
用量（token 与缓存命中）、试运行各阶段。**现在顺手给出这些字段几乎零成本；
等界面要用了再从一堆 `print` 里往外抠，就是重做。**

同一条约束的另一种说法（本仓库老规矩）：**界面只负责"调用逻辑 + 显示状态"，
不负责"判断"**。凡是 `if 退出码 == 0` 之类的判断，都该在逻辑核里，由逻辑核给出结论。
---

## 16. 开工前按官方文档核对的结果（2026-09-17）

§5 那节写死了 Anthropic 的参数，**其中几处是过期的**。开工时用 `claude-api` skill 逐条核对，
以下是**代码现在真正在用的值**（`ProviderPresets` / `AnthropicClient` 里有同样一份注释）。

| 项 | §5 里写的 / 凭记忆会写错 | **核对后的实际值** | 写错的后果 |
|---|---|---|---|
| `thinking` | `{"type":"enabled","budget_tokens":N}` | `{"type":"adaptive"}` | **400**（`budget_tokens` 在 4.6+ 已退场） |
| `effort` | low/medium/high | **low/medium/high/`xhigh`/`max`**；默认 `high`（不发=high）；写在 `output_config` 里 | 漏掉 xhigh/max = 少了两个真正有用的档 |
| 采样参数 | 可传 | `temperature`/`top_p`/`top_k` 在 4.6+ **一律 400** | 400 |
| `stop_reason` | — | `end_turn`/`stop_sequence`→ok；`max_tokens`/`model_context_window_exceeded`→truncated；`refusal`→refused；其余→other | 漏 `refusal` = 把拒绝当成功 |
| `usage` | — | `cache_read_input_tokens` / `cache_creation_input_tokens`（**两个数分开报**） | 分不清"没缓存"和"断点没生效" |
| 缓存最小前缀 | — | Opus 4.8 = **4096 token**；短于此**静默不缓存**（无报错，`cache_creation` 恒 0） | 以为缓存生效了，其实一直在全价重算 |
| `max_tokens` | 通用一个数 | **每家一个数**：DeepSeek 8192 / Anthropic 16000；非流式 >16000 易撞 HTTP 超时 | 给 DeepSeek 发 16000 = 被拒 |
| 模型 ID | `claude-opus-4-8` ✅ | Opus 4.8 / Sonnet 5 / Haiku 4.5 / Fable 5 均可用 | — |

**落进代码的两条**：
1. `ProviderPresets.PRESETS` 每家多两个字段：`max_tokens`（厂商上限）、`max_tokens_field`（字段名）；
   `KeyStore.effective_max_tokens() = min(用户的全局值, 厂商上限)` —— 判断在逻辑核里，界面只显示结果。
2. **能力矩阵由 `ChatClient.supports_*()` 回答，调用点按能力分支，不按厂商名分支。**

---

## 17. 执行结果（2026-09-17 当天）：A~H 全部完成，I（UI）推迟

| 步 | 状态 | 落在哪 |
|---|---|---|
| **A** KeyStore + ProviderPresets | ✅ | `autoload/key_store.gd`（v2 / 按 provider 分档）、`scripts/claude/provider_presets.gd` |
| **B** 方言层两家 | ✅ | `chat_client.gd` / `anthropic_client.gd` / `openai_compat_client.gd` + `tests/test_chat_clients.gd` |
| **C** 传输 | ✅ | `scripts/net/chat_job.gd` + `Jobs.join()` + `tests/test_chat_job.gd` |
| **D** PromptBuilder | ✅ | `scripts/claude/prompt_builder.gd` + `tests/test_prompt_builder.gd` |
| **E** 拼装 + 节级闸 | ✅ | `fence_extract.gd` / `section_gate.gd` / `chain_assembly.gd` + `tests/test_assembly.gd` |
| **F** RunJob + 解析闸 | ✅ | `scripts/sim/run_job.gd` / `parse_gate.gd` + `tests/test_run_gate.gd` |
| **G** GenerateSession | ✅ | `scripts/claude/generate_session.gd` |
| **H** headless 端到端 | ✅ | `tests/test_generate_session.gd` |
| **I** UI | ⏸ **推迟** | 并进统一 UI 规划那一轮 |

**全量回归**：前端 24 个 `--script` 测试逐个跑（加超时）全 `OK`；
后端 `pytest tests -q` → **227 passed**。

### 17.1 实施期间改掉的计划假设（**以 §16 的核对表为准**）

- `effort` 五档（计划只写三档）；`thinking` 只能 `adaptive`；
- **每家一个 `max_tokens` 上限**（DeepSeek 8192 / Anthropic 16000）——
  计划的"一个通用 max_tokens"会把 DeepSeek 撑爆；
- 计划 Step 1 的"anthropic 空 key 拒绝保存"**收窄**成"只在结构不合法时拒写"：
  照原话做会让"只想改 python_path"的用户被一个无关字段卡住。能不能发请求由
  `is_connected()` / `GenerateSession.start()` 拦，那才是它该拦的地方。

### 17.2 实施期间发现的**环境事实**（写下来，免得下次再摸一遍）

1. **网络完成事件要靠主循环推**：在 `SceneTree._init()` 里干等 `OS.delay_msec`，
   `HTTPClient` 会**永远停在 CONNECTING**。所以所有涉及网络的测试都必须由 `_process` 驱动。
2. `127.0.0.1:1` **不是**"连接被拒"—— 实测是被防火墙**丢包**（永远 CONNECTING）。
   所以"连不上"那条改用一个**会回话的本机假服务器**（`tests/mock_http.gd`）来验。
3. `OS.execute(read_stderr=true)` 把 stderr **并进同一个输出数组**，拆不出来。
   `RunJob` 因此不假装能分，只给一份原文 —— 判据本来也不看它（看退出码 + 产物 + trace 版本）。

### 17.3 明确**没做**的（不是漏，是排除在范围外）

- **界面**（设置页 / 生成对话框）—— 见 §15。
- **流式输出** —— v1 一次性返回（`PLAN_m3.md` §8 已写明不做）。
- `KeyStore.proxy` 存下来了但**没接进 `connect_to_host`**（`HTTPClient.set_http_proxy` 还没用上）。
- 自签证书的端点：`ChatJob._tls()` 用的是 `TLSOptions.client()`（**校验证书**），
  自签证书过不去 —— 这是**有意的**，宁可拒也不能用 `client_unsafe()`。

---

## 18. 补：没有界面时的验收手段 —— `tests/m3_chat.gd`

§15.3 说的"headless 驱动脚本"原先只做成了**测试**（`test_generate_session.gd`，
用假端点回基准链）。那只证明机制对，**不能让你拿真模型试**。补一个：

```bash
godot --headless --path godot --script res://tests/m3_chat.gd -- \
      config/raceway_demo/layout.json [存档目录] [设置文件]
```

交互命令：`:brief`（用布局里写的工艺说明开第一轮）、`:fallback`、`:try`、`:fix`、
`:save` / `:save!`、`:restart`、`:show`、`:usage`、`:help`。管道可喂 → 也是非交互验收脚本。

**实测过的四条**：
1. 没配 Key → **明确拒绝**并指出 `settings.cfg` 的绝对路径（不假装没配）；
2. 假 Key → 真发到 DeepSeek，拿回 401，归类 `auth`，**厂商原文照显**（连 JSON 原文一起）
   —— 顺带证明 DNS/TLS/HTTP 这条真路是通的；
3. `:fallback → :try → :save` 全离线走通，完工 **480.48 小时**（20.02 天，与基准一致）；
4. 第二次 `:save` 被"目标目录已有配置"挡下，`:save!` 才覆盖并留 `.bak-<时间戳>`，
   `generated.json` 里**没有 key**。

---

## 19. 补：让"AI 出的链"看得懂 —— AI 说明 + 工序清单（2026-09-17）

**闭环**：AI 读布局 → 出一版配置 → **给你两样读懂它的东西** → 你觉得 OK → 试运行。
「读布局 / 出配置 / 开第一轮 / 试运行」本来就能了，**缺的是"讲清楚"那一环**。

| | 谁产出 | 说什么 | 可靠吗 |
|---|---|---|---|
| **AI 说明** | AI，**同一次回复里顺带写**（schema §1 要求"说明 + 恰好一段围栏"） | 它**打算**怎么做，含"为什么" | 是**自述**，可能和实际写的链不符 |
| **工序清单** | **后端解析器**把 `process.toml` 解析一遍 dump 成 JSON，前端只渲染 | **实际**写成了什么 | 就是那份配置解析出来的，**不可能**不一致 |

**清单一定问后端要**（§20 的决定 1）：前端没有 TOML reader，自己扫一遍就是第二份读取器；
`ParseGate.digest_argv()` 走 `-c` 引导，调的是**同一个** `from_toml_split`。
**白赚**：链能不能被解析，从"按 `:try` 才知道"提前到"生成完就知道"。

**三种"不对劲"分开报**：python 跑不起来 → 只提醒（链没问题）；链解析不过 → 判失败 + 后端原文
（直接可 `:fix`）；模型没写说明 → 只提醒（产物一个字节没变）。

**两样都不落盘**：权威是三份 TOML + `generated.json`；存进 `config/` 只会诱使后来人
把"自述"当文档信。

**顺手修的 bug**：换链时没作废 `trial` → `save_to()` 会放行没验过的新链，
还在 `generated.json` 写 `"tested": true` + 上一版的 makespan。
现在链的写入收进唯一入口 `_set_chain()` / `_clear_chain()`，四件套一起换。

**新增/改动**：`fence_extract.gd`（出 `prose`）、`parse_gate.gd`（`digest_argv`/`interpret_digest`）、
`chain_digest.gd`（新，只渲染）、`generate_session.gd`（`S_DIGESTING` + 字段 + 收口）、
`prompt_builder.gd`（`_ask()` 补"先写说明再给围栏"）、`m3_chat.gd`（打印 + `:why`/`:steps`/`:raw`）。

**回归**：前端 25 个测试全 OK（新增 `test_chain_digest.gd`）；后端 `pytest` 227 passed。

**期间修掉一个真 bug**：`makespan` 原先按"含「完工」"去 report 里抠数字，抠到了
`完工口径：… 需求梁数=8` 的那个 8（且单位当成小时），界面显示成"完工 8.00 小时"。
现在只认 `makespan(` 那一行、单位从行内读、认不出就报 -1。详见 `TODO.md` 第 21.2 条。
