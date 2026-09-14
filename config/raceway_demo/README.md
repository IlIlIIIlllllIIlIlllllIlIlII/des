# raceway_demo（跑道型梁场）—— 布局正本 + 配置

**用途**：布局编辑器 / 回放（施工流程渲染）的基准数据集。自包含。
布局正本是 `layout.json`（在编辑器里手工调过），三份 TOML 是**生成物**，改布局请改 `layout.json` 后重新生成。

## 目录内容

| 文件 | 说明 |
|---|---|
| `layout.json` | **布局正本**（编辑器↔生成器↔回放器共用） |
| `scenario.toml` | 资源容量与行为参数（生成） |
| `process.toml` | 工序链 + 轨道 + 移动体 + 移动体池（生成） |
| `demand.toml` | 梁数与架梁计划（生成） |

回放用的 trace 不入库，跑一次即可生成（见下），落在 `results/raceway_demo/trace.json`。

## 场景

跑道型（raceway）预制梁场：2 条前进线 + 1 条共享返回线，两端由**横移台车**换向。

```
y=160  ┌──────────────── 龙门吊轨 gan（80~1000px = 460 m）────────────────┐
y=240  ┌──── 返回线 ret1（160 m）：空置，只作回程通道 ────┐
       │横                                                │横
y=360  │ 前进线1 fw1（160 m）：1#台座(在模板位) · 1#模板 · 1#养护棚 │移
y=480  │ 前进线2 fw2（160 m）：2#台座(在模板位) · 2#模板 · 2#养护棚 │轨
       └── 横移轨 xfer_head/xfer_head2 · xfer_tail/xfer_tail2 ──┘
左侧 钢筋加工区 · 胎架        中部/右侧 存梁台座1~4 · 装车台
```

- **每条前进线各自成一条闭环**（`pallet_raceway_fw1` / `_fw2`）：本线各站 → 线尾（横移轨）→
  返回线 → 线头（横移轨）→ 回起点。**一台台座只在自己那条线上跑**，不会穿过另一条线。
  （曾经把两条线折叠成一条共享环，结果每台台座每圈都要空车穿过另一条线。）
- **台座绑定**：工序链里第一次池 move 带 `bind = true` —— 在那一步派工挑一台台座并**绑定给这片梁**，
  之后全程沿用同一台（不再每次重新选车）。到 `place_storage` 用 `release_bound` 放走。
- **台座流水**：移动台座**初始就停在模板位上** → 骨架吊上来 → 浇筑 → 初凝 → 拆模 →
  沿前进线移到本线的**养护棚**蒸养 → 龙门吊吊到存梁台座。
  空台车经线尾横移台车上返回线、绕回线头，再经头部横移台车回到本线起点。
  两端各 **cap-1、两线共享** → 换向是可见的排队瓶颈。
- **环边长的口径**：每条边 = **沿物理轨道走出来的路径长度**（不是两点直线），
  闭环那条边（回程）强制绕返回线 —— 与回放画出来的路径完全一致。
- **龙门吊**：把养护完的梁从养护棚吊到存梁台座（`from_bound` = 取件点取"本梁绑定台座当前所在位置"，
  所以去的是梁实际所在的那个棚）；架梁时刻再从存梁台座吊到装车台。
- **存梁位按位管理**：每个存梁台座是一个独立 **cap-1 资源**（`resources.sto1..sto4`），
  卸梁那一步写成 `to = ['sto1',…,'sto4'] + occupy = true` —— 引擎在卸梁那一刻挑一个**空闲**的位；
  架梁放行时（`leave_storage`）才 `release_slot` 腾出来。台座比线多时也能轮流用满。
- **需求节奏**：8 片 B32，按 10/20/30/40 天分四批架梁（每批 2 片）—— 产成连续、装车分批。

比例 `scale_m_per_px = 0.5`（2 px/米）。2 台移动台座（1 m/s），1 台龙门吊（0.5 m/s），4 个存梁台座。

**资源命名与数量**（生成 `scenario.toml` 时确定）：
- 台车模型下 `beds` 就是**移动台座的槽位**，并没有独立的制梁台座 → 名字改成「移动台座」；
- 移动体用布局里给的名字（`p1`→「1#移动台座」、`g1`→「龙门吊」），而不是 `p1/p2/g1` 这种内部 id；
- **胎架只按画布上放的个数算**（本布局放了 1 个 → `resources.jig = 1`，名字就叫「胎架」）。
  不再拆成「顶板胎架 + 底腹板胎架」两份，也不按站点的容量字段放大 ——
  画布上放几个就是几个。

## 重新生成配置

```bash
cd E:/WorkingProject/des/godot
"C:/Users/Lenovo/Desktop/Godot_v4.7-stable_win64.exe" --headless --path . \
  --script res://tests/gen_fallback.gd -- \
  "E:/WorkingProject/des/config/raceway_demo/layout.json" \
  "E:/WorkingProject/des/config/raceway_demo"
```

（`gen_fallback.gd` 是确定性兜底生成器；M3 的 AI 对话生成是它的替代路径，产物格式相同。）

## 跑一次并导出 trace

```bash
cd E:/WorkingProject/des
python -m beamyard.main run \
  --scenario config/raceway_demo/scenario.toml \
  --process  config/raceway_demo/process.toml \
  --demand-file config/raceway_demo/demand.toml \
  -r 1 --out results/raceway_demo \
  --export-trace results/raceway_demo/trace.json
```

产物（`results/` 已 gitignore）：`report.txt`（产能/瓶颈/利用率）、`trace.json`（回放输入）。
回放器默认就读这两个路径（`godot/scenes/viewer/trace_viewer.gd` 顶部常量），打开即可看。

## 预期结果（基准）

| 指标 | 值 |
|---|---|
| makespan | ≈ 22.9 天（549.8 h） |
| 架梁满足率 | 100%（8/8 按期） |
| 瓶颈 | 移动台座槽位 88%、1#/2# 台座各 68%、蒸汽养护棚 52%、钢筋加工区/胎架 39% |
| 存梁位 | sto1 100%（3 片）、sto2 41%（2 片）、sto3 / sto4 各 53%/58%（各 1 片）—— 四个位都用上 |
| 产成时刻 | 156.5 / 186.7 / 278.4 / 309.9 / 400.5 / 428.8 / 524.1 / 549.8 h |
| 装车时刻 | 240 / 480 / 720 / 960 h（每批 2 片） |
| 台座走行 | p1 8 次 1,403 m（本线环长 440.5 m）、p2 8 次 1,762 m（560.0 m） |
| trace | 1628 事件 · 8 种事件类型齐全 · 3 条轨道（2 条台车环 + 1 条龙门吊环）· 3 个移动体 |

重新生成后与上表明显不符时，先查 `layout.json` 与生成器的改动。
