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
| 派生方式 | `generic.sh` 统一承接：`placement: "workspace"` 走 `cmux new-workspace --command` + `initial_prompt_style` 直启骨架（`agy` 用 `flag:-i`，`grok` 用 `positional`），并在解析出新工作区后 best-effort 重排至源会话正下方；`tab`/`split` 走通用建窗格与就绪探测 | `opencode.sh` 调 `opencode api session.create`（默认强锁 `agent: "plan"`，禁命令行 `--mode`，仅按静态角色配置 `roles.<role>.harnesses.opencode.mode` 允许非编码角色指定主代理，3 次因果串行 API 调用）；按 `spawn_cwd: "~"` 统一归属 `$HOME`，复用已有 `$HOME` 工作区，仅无匹配 TUI 时自动拉起一个（不注入 `CMUX_MUNICATE_STATE_DIR`） |
| 唤醒投递 | `cmux paste --submit`；单行 ≤ 200B 且无控制符内联，超限或多行落盘 `messages/<id>.md` + 50 字首行摘要 | `opencode api session.prompt`（`delivery: "queue"`）；≤ 32 KB 空行区隔全量内联，超限（或 `CMUX_MUNICATE_INLINE_MAX_BYTES=0`）落盘 + 首行摘要 |
| 忙时与弹窗保护 | `agy` 驱动结合 Hook 状态机（`idle`/`busy`/`blocked`）与 `───` 分隔线屏读，`grok` 驱动结合 8 项 Grok 生命周期 Hook（`SessionStart`/`UserPromptSubmit`/`PreToolUse`/`Notification`/`Stop`/`StopCancelled`/`StopFailure`/`SessionEnd`，过滤带 `subagentType` 的子会话事件，`Notification` 仅 `permission_prompt` 标 `blocked`、`idle_prompt` 标 `idle`，`Stop` 校验 `reason == "end_turn"`），忙时/弹窗落盘 `pending/` 等空闲自动排空；通用驱动失败后 60 秒异步补投 | OpenCode Server 原生队列，当前回合结束自动消费 |
| 会话关闭（`cmux-municate dismiss`） | 先调 `cmux close-surface`；若为独立工作区最后窗格（`Cannot close the last surface`），自动反查所属工作区并带 `--force` 调用 `cmux close-workspace`；真实关闭失败保留注册 | 默认仅注销不删会话；显式传 `--delete-session` 调 `session.remove` |
| 身份识别 | `CMUX_SURFACE_ID`（带 Hook 驱动额外绑定只读 `meta.session_id`，投递与发信前核验窗格 `.state` 一致性） | 优先 `OPENCODE_SESSION_ID`，无共享窗格碰撞 |

### 2.2 声明式多 Harness 扩展与四级投递分发

- **统一配置与常规 CLI 扩展**：`config.json`（`default_role`、`roles`、`harness_info`）统一承载角色路由与 Harness 静态能力。Harness 按 3 级选择（`--as` > `roles.<role>.default_harness` > `opencode`），并在建窗格/会话前先校验目标可执行文件可用性；模型按 5 级选择（`--model` > OpenCode `toolbar_preset` 三态 > 角色静态模型 > Harness 默认模型 > CLI 默认），`agy` 与 `grok` 额外支持启动前模型校验降级（`agy` 另支持 `<base>-<effort>` 目录兼容）。接入新的终端 Harness 只需新增 `harness_info` 配置，调用 `cmux-municate spawn --role <role> --task-file - <name>` 时无需传底层参数。
- **单机全局通道与注册表治理**：
  - 默认走 `default/` 全局通道跨工作区互通，按需用 `--channel <slug>` 隔离；`spawn` 遇 `sessions.json` 同名 key 免远程判活直接追加 4 位时间短 hash，`route: "cmux"` 的 `init` 仅在旧地址经完整终端清单（或 `opencode:` API）确认 `stale` 时允许原地覆盖以恢复原名，且清理同窗格别名时保留 `session_id` 不同的独立绑定。
  - `route: "cmux"` 会话校验与按需重绑采用「公共层统一契约 + 驱动层薄适配」：具备 Hook 的驱动（首期为 `agy` 提取 `.conversationId`、`grok` 提取 `.sessionId // .session_id`，无该字段时优雅降级）负责写入窗格 `.state` 的 `session_id`，并由初次登记与 Hook 共同首次只读补写 `.meta.<name>.session_id`（无显式 `harness` 时同步记录 `meta.session_driver`），平时不因临时切窗格或切会话改写 `.sessions` 地址；公共投递层与冷表复活在原窗格失效、进程退出或切走会话时扫描完整存活终端清单中同驱动的 `.state` 按 `session_id` 反查，仅在唯一命中时原地重绑并保留该窗格既有其他登记，0/多命中（冷表保留不删）或源端身份偏移/多匹配均按阻塞报错停止；异步队列粘贴前同步复核 `session_id`，无 Hook 的通用 CLI（`claude`、`codex`、`opencode-pane` 等）走窗格存活校验 + `init` 原地覆盖 `stale`。
  - `dismiss --all-spawned` 仅关闭当前 `caller` 派生的子会话（`--all-in-channel` 才扩至全通道）；每次 `dismiss` 在活跃登记超过 30 条且距上次清理满 24 小时后，自动执行一次零 `session.get` 兜底清理（清已关窗格，将空闲超 3 天或超 60 条 LRU 且无未闭合 `ask` 的条目迁入上限 5000 条的 `archived.json`，老 `caller` 按旧短名访问时判活自动复活）。
  - `roster --probe` / `roster --prune` 优先调用 1 次无参 `opencode api session.list` 作快路径缓存（校验 `.time.archived == null`），未命中或失败条目回退 12 并发 `session.get`。
- **四级投递分发规则（兜住手工 `cmux-municate init` 的无 `.meta` 窗格）**：
  1. `address` 以 `opencode:` 开头 → `opencode` 驱动；
  2. 查询 `sessions.json` 中 `.meta[name].harness` 对应的 `driver`；
  3. 无 `.meta` 但存在 `pending/<workspace>/<surface>.state` → `agy` 驱动；存在 `pending/<workspace>/<surface>.grok.state` → `grok` 驱动；
  4. 其余 → `generic` 驱动。
- **未闭合提问与 Hook 驱动队列排空**：收件箱、队列和注册表归档保护共用按 `ask.id` 的判定；非 `ask` 根级旧回复按协议的历史规则解析。`agy` 与 `grok` 驱动共用 `pending/<workspace>/` 队列目录与事件有效判定，校验 `sessions.json` 中的目标归属后，仅对 `ask` 检查该条提问是否仍未闭合；`send` 不受闭合状态影响。
- **新工作区落位重排（`route: "cmux"`）**：
  - `cmux new-workspace` 默认按当前 UI 聚焦工作区插入；为避免后台派生受焦点漂移影响，`bin/drivers/generic.sh` 的 `municate_cmux_place_workspace()` 在 `new_workspace=1` 并解析出新工作区 UUID 后，优先用 `CMUX_SURFACE_ID` 在 `system.tree` 反查源工作区 UUID 与所属 `window.id`（未命中时再回退校验 `CMUX_WORKSPACE_ID` 存在于 `.windows[].workspaces[]`，避免 pane 移动后环境变量过时或误将 window ID 当作工作区）。
  - 仅当源工作区与新工作区同属一个 `window.id` 且两者 UUID 不同时，统一传 UUID best-effort 执行 `cmux reorder-workspace --workspace <new_ws> --after <source_ws>`；命令失败或旧版 `cmux` 不支持时静默降级，不阻塞 `spawn`。
  - 不额外处理 Workspace Group 归组；源工作区为 pinned 时沿用 cmux 行为落到未置顶区首行；同源连续派生呈 LIFO 顺序；`bin/drivers/opencode.sh` 工作区拉起行为保持不变。
- **OpenCode 统一派发目录与工作区复用**：
  - `harness_info.opencode` 默认声明 `"spawn_cwd": "~"`（`bin/lib/core.sh` 的 `agent_harness_spawn_cwd()` 展开为归一化 `$HOME` 传给 `session.create` 的 `location.directory`，`agy` 仍跟随 `$PWD`），统一归属 `~` 主 Resume 列表（环境纪律：不要在 `~` 根目录放 `AGENTS.md`，子仓库嵌套 `AGENTS.md` 由 OpenCode 按路径懒加载）。
  - `bin/drivers/opencode.sh` 通过 `agent_opencode_has_live_tui()`（`system.tree` + 单次 `ps -eo pid=,tty=,args=` 纯 Bash `case` 匹配，排除 `mini` 等非分页子命令 + 位置参数 / `lsof -n -P` 核验真实目录，约 65ms）三态检测活跃 TUI：存在匹配 `~` 的 TUI 直接复用；确认缺失时自动 `cmux new-workspace --name OpenCode --cwd "$target_dir" --focus false --command "<opencode> --session <sid>"`（严禁注入 `CMUX_MUNICATE_STATE_DIR`）；无头环境跳过拉起。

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

本机 OpenCode TUI 插件采用**依赖反转**，确保内层通用插件零硬编码知晓 `cmux-municate`：

- **唯一外层适配插件（`integrations/opencode-tui/cmux-municate-ui/`，软链至 `~/.config/opencode/tui-plugins/cmux-municate-ui`）**：
  - 监听 `session.created`，校验 `data.parentID` 为空且 `metadata["cmux-municate"].route === "api"`。
  - **前置预设绑定与零实例竞态补齐**：通过带去重 `hydrated` 集合的 `syncBusPreset(sid, metadata)`，在 `session.created` 中先于 `tabs.enabled()` / `sourceIsHere` 与 `tabs.open(sid)` 调用（保留 `null` 哨兵阻断 `lastPresetId` 覆盖显式 `--model`）；同时在 `setup()` 启动时同步一次 `router.current()` 并监听 `session.viewed` 对 30 秒内新建的 `route === "api"` 会话补齐预设，避免零实例 `opencode --session` 漏接 `session.created`。
  - **多窗口防重复弹 Tab**：`from_session` 非空时沿用 `sourceIsHere` 仅在发起方窗口开 Tab；`from_session` 为空（跨 Harness 如 `agy` 派发）时，仅当 `normalizeDir(context.location?.directory) === normalizeDir(data.location?.directory)` 时调用 `tabs.open(sid)`。
  - **与加载顺序无关的活动卡片注册**：在 `tui.ts` 内以 `??=` 懒初始化 `globalThis[Symbol.for("opencode.tui.grok-style-activities")]` 并注册四动词卡片适配器（覆盖 `spawn`/`ask`/`answer`/`send`/`inbox`/`thread`/`roster`、`[Jump]` 跳转与非零退出标红）；同时建议在 `cli.json` 中将 `cmux-municate-ui` 置于插件列表末尾双保险。
  - **热重载清理**：`dispose` 同时释放事件监听与活动卡片注册。
- **可选内层通用插件契约**：
  - `prompt-toolbar`：通过 `Symbol.for("opencode.tui.prompt-toolbar")` 暴露经合法性校验的 `setSessionPreset`（仅接受 `null` 或合法预设 ID），并在 `dispose` 时按引用比对清理全局符号。
  - `grok-style-activities`：通过 `Symbol.for("opencode.tui.grok-style-activities")` 消费外部提取器并保留其显式返回的 `status: "error"` 错误状态。
- **双向兜底**：缺失 `cmux-municate-ui` 时内层插件零报错回退默认行为；缺失任一内层插件时 `cmux-municate-ui` 通过可选链静默降级。

---

## 5. 演进留档与待办观察

- **OpenCode 兼容无分页（无 Tab）模式**：当前 `cmux-municate-ui` 强依赖 OpenCode `cli.json` 开启 `"tabs": { "mode": "on" }` 以实现派生会话后台自动开 Tab；待办研究无分页模式下的替代交互（如 toast 提示、快捷键直跳子会话或按需唤起独立会话窗格），降低外部 OpenCode 用户的上手门槛。
- **Grok Build 驱动与检索站角色**：通过 `bin/drivers/grok.sh` 接入 Grok Build（解析 `grok models` 列表行校验降级、`positional` 位置参数直启、8 项生命周期 Hook 状态机并过滤 `subagentType` 与按 `notificationType`/`reason` 分流、`pending/` 忙时排空队列、空白 composer 含 `Build anything` 占位屏读保护，以及可选 `context_window` 注册后入队在首个空闲窗口自动发送 `/context-window <size>`），支持在 `config.json` 中配置常驻复用的 `research` 检索角色；Claude Code / Codex 仍通过 `config.json` 以 `"driver": "generic"` 零代码接入。
- **第三方套壳 TUI（如 `agy-pi`）**：因 `agy acp` 尚未开放 `rewind`/`undo` RPC 暂缓推进，通用适配设计与实测基线留档于 [tui-wrapper-guide.md](tui-wrapper-guide.md)。
- **路由 B 本地 HTTP 直连观察**：`opencode api` CLI 冷启动约 44ms；如有高频批量派发需求，可在 `bin/drivers/opencode.sh` 增加直连 `~/.local/state/opencode/service.json` 的 `curl` 快路径（失败自动回退 CLI）。
