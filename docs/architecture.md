# cmux-municate 架构与设计

## 1. 定位与核心边界

`cmux-municate` 衍生自开源 [`0xNekr/cmux-bus`](https://github.com/0xNekr/cmux-bus)（Apache-2.0），目标是在 `cmux` 终端环境下建立一套**统一、轻量、无桌面壳依赖、人在回路优先**的跨 Harness 多会话协作基础设施，使 `opencode`、`agy` 及任意后续声明式接入的终端 Harness 都能以极简体感两两协作。

### 1.1 四动词协作模型

日常协作收口为 **4 个原生动词**，直接对应 `bus.jsonl` 的原生事件类型：

| 核心命令 | 事件类型 | 默认状态 | 语义 |
|---|---|---|---|
| `cmux-municate spawn` | 首条任务写入 `send` | `done` | 一步建总线、自注册、拉起子会话并投递冷启动简报，天然闭环不污染收件箱 |
| `cmux-municate ask` | `ask` | `open` | 开独立问答线程，用于阶段答疑、阻塞上报与执行完成后邀请只读复审 |
| `cmux-municate answer` | `answer` | `done` | 绑定目标 `ask.id`，按 `(from, ref)` 原子幂等去重；投递失败后可用 `--redeliver` 重送原事件 |
| `cmux-municate send` | 默认 `send`（可选 `ask`/`answer`/`block`） | `done` | 单向通知，不要求回传；`block` 仅允许发给 `user`（`status="blocked"`） |

### 1.2 硬边界与设计约束

1. **全 CLI、零仓库污染**：纯 Bash + `jq` + `cmux` CLI；默认外置单机全局通道（`${XDG_STATE_HOME:-~/.local/state}/cmux-municate/default/`），不在业务仓库写入任何文件。
2. **人在回路门禁**：OpenCode 路由（`route: "api"`）默认强锁 `plan` 模式启动并禁止通过命令行 `--mode` 覆写，编码角色（`exec`/`plan`/`general`）必须等人核对方案并手动切 Build 授权落盘；仅允许用户在静态配置 `roles.<role>.harnesses.opencode.mode` 中为非编码角色（如 `research`）声明专用主代理起步；不设无人值守超时打断，保障人工审阅节奏。
3. **严禁自动关闭会话**：复审通过后保留子会话承接后续跟进，仅在人工显式执行 `cmux-municate dismiss` 时清理。
4. **术语统一**：注册表中性成员统一称 `session`（`sessions.json`），派生与问答相对关系称 `caller` / `callee`，消息收发方称 `from` / `to`，多路由目标统一称 `address`，底层工具类型统一称 `harness`，消息投递动作统一称 `deliver`。

---

## 2. 总体架构：统一数据面 + 声明式驱动层

系统将**状态存储（数据面）**、**投递与 Hook 回调（`cmux-municate deliver`）**与**Harness 适配（`bin/drivers/`）**解耦：

```mermaid
flowchart TD
  subgraph CLI["单一主入口 cmux-municate（10 个用户子命令 + 1 个内部子命令）"]
    V4["四动词：spawn / ask / answer / send"]
    AUX["管理与查询：roster / dismiss / inbox / thread / init"]
    CFG["配置诊断：config"]
  end

  subgraph Core["统一底座"]
    LIB["bin/lib/core.sh + registry.sh<br/>通道数据面 / 门铃与首行摘要 / 懒清理与冷表复活 / 四级分发"]
    DEL["bin/cmd/deliver<br/>--agy-hook / --drain-agy / --grok-hook / --drain-grok / --retry-doorbell / --initial-prompt"]
  end

  subgraph Drivers["Harness 驱动层（bin/drivers/）"]
    G["generic.sh<br/>通用 cmux 窗格 + 直启骨架 + 单窗格 workspace 关闭"]
    A["agy.sh<br/>agy 模型校验降级 / Hook 状态机 / pending 队列 / 弹窗屏读"]
    K["grok.sh<br/>grok 模型校验降级 / Hook 状态机 / pending 队列"]
    O["opencode.sh<br/>OpenCode API 3 次快路径 / Plan 锁 / Context 持久化"]
  end

  subgraph Conf["声明式配置（~/.config/cmux-municate/）"]
    C["config.json<br/>角色和 Harness 定义"]
  end

  V4 --> LIB
  AUX --> LIB
  CFG --> LIB
  LIB --> DEL
  LIB --> Drivers
  Conf --> LIB
```

### 2.1 双路由对比

| 维度 | 路由 A（`route: "cmux"`） | 路由 B（`route: "api"`） |
|---|---|---|
| 适用 Harness | `agy`、`grok`、`opencode-pane`、`claude`、`codex` 及任意声明式新增的终端 CLI | `opencode` |
| `sessions.json` 地址 | `<CMUX_SURFACE_ID>`（UUID 或 `surface:N`） | `opencode:<ses_...>` |
| 派生方式 | `generic.sh` 统一承接：`placement: "workspace"` 走 `cmux new-workspace --command` + `initial_prompt_style` 直启，并将新工作区 best-effort 重排至源会话正下方；`tab`/`split` 走通用建窗格与就绪探测 | `opencode.sh` 调 `opencode api session.create`（默认强锁 `plan`，禁命令行 `--mode`，仅静态配置允许非编码角色指定主代理）；统一归属 `$HOME` 并复用已有活跃 TUI，缺失时自动拉起 |
| 唤醒投递 | `cmux paste --submit`；单行 ≤ 200B 且无控制符内联，超限或多行落盘 `messages/<id>.md` + 50 字首行摘要 | `opencode api session.prompt`（`delivery: "queue"`）；≤ 32 KB 空行区隔全量内联，超限（或 `CMUX_MUNICATE_INLINE_MAX_BYTES=0`）落盘 + 首行摘要 |
| 忙时与弹窗保护 | `agy` 与 `grok` 驱动结合生命周期 Hook 状态机、底部屏读与 `pending/` 队列等空闲自动排空（细节见 [implementation.md](implementation.md)）；通用驱动失败后 60 秒异步补投 | OpenCode Server 原生队列，当前回合结束自动消费 |
| 会话关闭（`cmux-municate dismiss`） | 先调 `cmux close-surface`；若为独立工作区最后窗格（`Cannot close the last surface`），自动反查所属工作区并带 `--force` 调用 `cmux close-workspace`；真实关闭失败保留注册 | 默认仅注销不删会话；显式传 `--delete-session` 调 `session.remove` |
| 身份识别 | `CMUX_SURFACE_ID`（带 Hook 驱动额外绑定只读 `meta.session_id`，投递与发信前核验窗格 `.state` 一致性） | 优先 `OPENCODE_SESSION_ID`，无共享窗格碰撞 |

### 2.2 声明式多 Harness 扩展与四级投递分发

- **统一配置与常规 CLI 扩展**：`config.json`（`default_role`、`roles`、`harness_info`）统一承载角色路由与 Harness 静态能力。Harness 按 3 级选择（`--as` > `roles.<role>.default_harness` > `opencode`），并在建窗格/会话前先校验目标可执行文件可用性；模型按 5 级选择（`--model` > OpenCode `toolbar_preset` 三态 > 角色静态模型 > Harness 默认模型 > CLI 默认），`agy` 与 `grok` 额外支持启动前模型校验降级（`agy` 另支持 `<base>-<effort>` 目录兼容）。接入新的终端 Harness 只需新增 `harness_info` 配置，调用 `cmux-municate spawn --role <role> --task-file - <name>` 时无需传底层参数。
- **单机全局通道与注册表治理**：
  - 默认走 `default/` 全局通道跨工作区互通，按需用 `--channel <slug>` 隔离；`spawn` 遇 `sessions.json` 同名 key 免远程判活直接追加 4 位时间短 hash，`route: "cmux"` 的 `init` 仅在旧地址经完整终端清单（或 `opencode:` API）确认 `stale` 时允许原地覆盖以恢复原名，且清理同窗格别名时保留 `session_id` 不同的独立绑定。
  - `route: "cmux"` 会话校验与按需重绑采用「公共层统一契约 + 驱动层薄适配」：具备 Hook 的驱动（`agy`、`grok`）将底层逻辑会话 ID 写入窗格 `.state` 并首次只读补写 `.meta.<name>.session_id`；投递与冷表复活在原窗格失效或切走会话时按 `session_id` 唯一反查重绑，0/多命中与源端身份偏移均按阻塞报错停止；当底层会话 ID 因撤销首条消息重发或 Fork 变更时，全 Harness 统一支持 `cmux-municate init [--opencode] --rebind <name>` 显式接管（保留派生元数据并禁止抢占异窗格存活会话），`agy` 额外支持基于首条 `USER_INPUT` 独立门铃头行与 `bus.jsonl` 事件核验的受控自动重绑（设计见 [session-rebind-design.md](session-rebind-design.md)，施工细节见 [implementation.md](implementation.md)）。
  - `dismiss --all-spawned` 仅关闭当前 `caller` 派生的子会话（`--all-in-channel` 才扩至全通道）；每次 `dismiss` 在活跃登记超过 30 条且距上次清理满 24 小时后，自动执行一次零 `session.get` 兜底清理（清已关窗格，将空闲超 3 天或超 60 条 LRU 且无未闭合 `ask` 的条目迁入上限 5000 条的 `archived.json`，老 `caller` 按旧短名访问时判活自动复活）。
  - `roster --probe` / `roster --prune` 优先调用 1 次无参 `opencode api session.list` 作快路径缓存（校验 `.time.archived == null`），未命中或失败条目回退 12 并发 `session.get`。
- **四级投递分发规则（兜住手工 `cmux-municate init` 的无 `.meta` 窗格）**：
  1. `address` 以 `opencode:` 开头 → `opencode` 驱动；
  2. 查询 `sessions.json` 中 `.meta[name].harness` 对应的 `driver`；
  3. 无 `.meta` 但存在 `pending/<workspace>/<surface>.state` → `agy` 驱动；存在 `pending/<workspace>/<surface>.grok.state` → `grok` 驱动；
  4. 其余 → `generic` 驱动。
- **未闭合提问与 Hook 驱动队列排空**：收件箱、队列和注册表归档保护共用按 `ask.id` 的判定；`agy` 与 `grok` 共用 `pending/<workspace>/` 队列目录，仅对 `ask` 检查是否仍未闭合，`send` 不受闭合状态影响。
- **新工作区落位重排与 OpenCode 工作区复用**：`route: "cmux"` 新派生工作区按源工作区位置 best-effort 重排至其正下方；`opencode` 统一归属 `$HOME` 并通过活跃 TUI 三态检测按需复用或自动拉起（实现细节见 [implementation.md](implementation.md) 第 2 节）。
- **cmux 多 ID 分层寻址**：`send` / `ask` 原生识别运行时 `surface_id`/`workspace_id`/`pane_id`、短引用（`surface:N`/`workspace:N`/`pane:N`）、粘贴键值（`workspace_id=`/`surface_id=`）及新旧 `cmux://` 链接，按「实时 `system.tree` → `surface.catalog` → `session-*.json` 兜底且回查实时树存活」三层解析，多终端工作区统一 fail-closed 并列出候选（设计见 [cmux-id-resolution-design.md](cmux-id-resolution-design.md)，施工细节见 [implementation.md](implementation.md) 第 5 节）。

---

## 3. 核心协作时序

```mermaid
sequenceDiagram
  participant U as 人工
  participant C as Caller（发起方）
  participant B as cmux-municate
  participant W as Callee（执行会话）

  U->>C: 提出需求与验收目标
  C->>B: cmux-municate spawn --role exec --task-file -
  B->>W: 创建会话（OpenCode Plan 锁）+ 首条 send 简报
  opt 本地核对有新增疑点
    W->>B: cmux-municate ask 发起独立提问
    B->>C: 投递 ask 门铃
    C->>B: cmux-municate answer 一次性答复（dedupe-answer）
    B->>W: 投递 answer 门铃
  end
  W-->>U: 输出最终执行方案，停下等切 Build
  U->>W: 核对方案并切 Build 明确授权
  W->>W: 集中落盘与自检
  W->>B: cmux-municate ask 邀请只读复审（附证据）
  B->>C: 投递 ask 门铃（长文自动带首行摘要）
  C->>C: 只读复审代码与证据
  alt 存在阻塞（最多 3 轮）
    C->>B: cmux-municate answer 指明阻塞与定位
    B->>W: 投递复审意见，修复后再次 cmux-municate ask
  else 复审通过
    C->>B: cmux-municate answer 确认通过
    C-->>U: 汇报通过（保留子会话）
  end
```

---

## 4. OpenCode TUI 依赖反转架构

本机 OpenCode TUI 插件采用**依赖反转**，确保内层通用插件零硬编码知晓 `cmux-municate`（函数级实现与事件竞态细节见 [implementation.md](implementation.md) 第 3 节）：

- **唯一外层适配插件（`integrations/opencode-tui/cmux-municate-ui/`，软链至 `~/.config/opencode/tui-plugins/cmux-municate-ui`）**：负责监听新建会话事件、前置同步模型预设、按目录隔离防多窗口重复弹 Tab、注册四动词活动卡片及热重载清理。
- **可选内层通用插件契约**：`prompt-toolbar`（模型预设绑定）与 `grok-style-activities`（活动卡片渲染）仅通过全局 Symbol 契约解耦协作。
- **双向兜底**：缺失 `cmux-municate-ui` 时内层插件零报错回退默认行为；缺失任一内层插件时 `cmux-municate-ui` 静默降级。

---

## 5. 待办观察与演进边界

- **OpenCode 兼容无分页（无 Tab）模式**：当前 `cmux-municate-ui` 依赖 OpenCode `cli.json` 开启 `"tabs": { "mode": "on" }` 以实现派生会话后台自动开 Tab；待研无分页模式下的替代交互（如 toast 提示、快捷键直跳或按需唤起独立窗格）。
- **第三方套壳 TUI（如 `agy-pi`）**：因 `agy acp` 尚未开放 `rewind`/`undo` RPC 暂缓推进，通用适配设计与实测基线见 [tui-wrapper-guide.md](tui-wrapper-guide.md)。
- **路由 B 本地 HTTP 直连观察**：`opencode api` CLI 冷启动约 44ms；如有高频批量派发需求，可在 `bin/drivers/opencode.sh` 增加直连 `~/.local/state/opencode/service.json` 的 `curl` 快路径（失败回退 CLI）。
- **Grok 自动溯源重绑**：待 Grok Build Hook 提供可靠的 turn-0 证据源后，可按 [session-rebind-design.md](session-rebind-design.md) 同一公共层契约接入；当前统一由 `init --rebind` 兜底。
