# cmux-municate 通用套壳 TUI 前端接入指南

> **当前状态：暂缓推进（等待 `agy acp` 开放完整接口）**
> - **暂缓原因**：实测验证当前 `agy acp` 协议尚未暴露 `rewind` / `undo` RPC；而合规薄客户端（如 `pi-antigravity-thin-client` 0.6.0）硬锁 `enableSqliteFork: false`（禁止直接改写 `agy` 本地 SQLite）且禁止历史回放。一旦在套壳端执行 `/tree` / `/fork` 或回滚到历史消息后再续写，`turn-coordinator.ts` 会直接抛出 `RESUME_DIVERGED_REFUSED` 拒绝继续。
> - **恢复触发条件**：当 `agy acp` 原生开放 `rewind` / `undo` 及完整会话分支接口，或未来需要为其他底层 Harness 接入第三方/自研套壳 TUI 时，可直接按本指南续接落地，无需重复调研。
> - **当前过渡路线**：日常继续使用原生 `agy`（可搭配状态栏插件与终端/`cmux` 改色）；本指南已完整沉淀通用声明式适配方案、社区排坑结论与 `agy-pi` 实测基线，作为后续重启时的唯一真相源。

---

## 1. 适用范围与分层架构

本指南适用于**底层 Agent Harness 保持不变（仍走 `cmux-municate` 路由 A）**、仅将外层交互终端替换为第三方或自研套壳 TUI 前端的场景（例如 Pi + `pi-antigravity-thin-client`、`agy-tui`、`Toad`、`lucid`、`opencode-acp-client` 等）。

### 1.1 不变层与易断层

换套壳 TUI 时，底层运行时、工具与总线协议不变，变化集中在**外层 CLI 入口、终端画面与协议透传边界**：

```mermaid
flowchart LR
  subgraph Stable["不变层 (零改动)"]
    BUS["bus.jsonl / sessions.json<br/>messages/*.md"]
    ENV["CMUX_SURFACE_ID<br/>CMUX_MUNICATE_STATE_DIR 继承"]
    SKILL["底层原生规则与<br/>cmux-municate Skill"]
  end

  subgraph Fragile["易断层 (换壳必查)"]
    CMD["启动命令 / 模型映射<br/>首条任务直启"]
    SCR["主动弹窗检测 / 屏读<br/>就绪探测 & --force"]
    PERM["权限模式与命令放行<br/>配置隔离透传"]
    LIFE["粘贴限制 / 会话续接<br/>TOS 与计费边界"]
  end

  BUS --> CMD
  CMD --> SCR
  SCR --> ENV
  ENV --> SKILL
  PERM -.-> LIFE

  classDef ok fill:#14291f,stroke:#4ade80,color:#dcfce7
  classDef warn fill:#1f2937,stroke:#f59e0b,color:#fef3c7
  class BUS,ENV,SKILL ok
  class CMD,SCR,PERM,LIFE warn
```

- **通常零改动的部分**：
  1. **数据面与协作命令**：`bus.jsonl`、`sessions.json`、`messages/*.md` 与 `cmux-municate send` / `cmux-municate ask` / `cmux-municate answer` / `cmux-municate inbox` / `cmux-municate thread` 全部不变。
  2. **身份识别与环境变量穿透**：底层子进程（如 `agy acp`）与 Shell 工具需继承 `CMUX_SURFACE_ID` 供 `municate_current_session()` 反查身份；隔离通道可透传 `CMUX_MUNICATE_CHANNEL` 或 `CMUX_MUNICATE_STATE_DIR`。
  3. **底层原生规则与 Skill**：合规薄客户端不覆盖底层系统提示词与配置，底层 Harness 仍照常读取全局指令与 `cmux-municate` Skill，响应统一门铃 `[cmux-municate <type> · <from> · <id>]`。

### 1.2 通用命名与合规底线
- **命名与并存**：在 `~/.config/cmux-municate/config.json` 的 `harness_info` 中新增独立 Harness，统一采用 **`<核心名>-<套壳名>`**（如 `agy-pi`、`agy-tui`），与原生 Harness（如 `agy`）长期并存，不原地覆写，随时可回退。
- **薄客户端合规边界**：严格区分“纯 UI 外壳（保留底层运行时、工具、鉴权与历史）”与“重桥接（接管 Agent Loop、注入外层工具/系统提示词或回放历史）”。后者极易触发上游账号风控。
- **避免触发异常计费**：部分底层 Harness 对自定义 `--agent` 或非默认模式有差异化配额计费，套壳包装必须默认透传官方默认 agent。

---

## 2. 通用声明式底座与 6 类耦合点

套壳适配统一通过 **`config.json` 的 `harness_info` 声明 + `bin/drivers/generic.sh` 通用骨架 + 统一状态标记协议** 驱动（声明式字段已在 `generic.sh` 中就位）。角色默认和参数覆盖在 `roles` 中配置。

### 2.1 `harness_info` 声明式套壳字段（通用抽象）

| 字段 | 含义 | 示例（以 `agy-pi` 为例） |
|---|---|---|
| `backend_harness` | 指定底层 Harness 名称；模型可用性校验复用该 Harness 的真实二进制（而非套壳本身） | `"agy"` |
| `model_prefix` | 通过底层裸模型校验后，拼入套壳 CLI 启动命令时自动补充的前缀（校验前若已带前缀则先剥离） | `"antigravity/"` |
| `effort_flag` | 思考等级 CLI 参数（直接复用 `bin/drivers/generic.sh` 拼接逻辑） | `"--thinking"` |
| `initial_prompt_style` | 直启首条任务的传递方式（如 `"flag:-i"` / `"positional"` / `"paste"`） | `"positional"` |
| `ready_timeout` | 按 Harness 覆盖默认 25 秒的 TUI 就绪超时（仅命令行未显式传 `--ready-timeout` 时生效） | `60` |
| `placement` | 默认落位方式（`"workspace"` 或 `"tab"`） | `"workspace"` |

### 2.2 必须核查与适配的 6 类耦合点

1. **启动命令、模型映射与无 `--task` 直启竞态**
   - `bin/cmd/spawn` 与 `bin/drivers/generic.sh` 统一由上述声明式字段驱动。
   - **裸模型校验顺序**：务必先用不带 `model_prefix` 的裸模型 ID 校验底层 CLI（如 `agy models`），通过后再在构造启动命令时补上 `model_prefix`。
   - **无 `--task` 直启防丢失**：新工作区直启且 `task_set=0`、`no_say=0` 时，不可跳过就绪探测直接 `cmux paste --submit` 问候语（套壳冷启动较慢会丢消息）；应将问候语同样走 `initial_prompt_style` 直传，或在发送前显式等待 TUI 就绪。
   - **不支持参数的显式拒绝**：若某套壳无法在单次启动时透传 `--mode`，`cmux-municate spawn` 收到 `--mode` 时应直接报错退出并提示替代方式，切忌静默忽略。

2. **忙碌态 `--force` 与「粘贴前主动弹窗保护」（最易静默退化或误粘贴）**
   - **关键坑点**：根据 `manaflow-ai/cmux` `docs/cli-contract.md` 的 `surface.input_state` 契约，Draft Guard **仅对 `cmux` 内置识别为 agent 的窗格生效**（*"Surfaces without an agent are never blocked"*）。对于第三方套壳 TUI，审批弹窗打开时 `cmux paste --submit` 可能根本不会报 `waiting on a question or dialog`，而是**直接成功粘贴进弹窗**！
   - **通用解法（主动检测优先 + 确定性状态标记）**：
     - 对支持扩展或主题定制的套壳，统一约定在底栏输出极简机器可读状态标记：**`[cmux:idle]` / `[cmux:busy]` / `[cmux:dialog]`**（切忌用覆盖整栏的 `setFooter`，优先使用 `setStatus` 等独立状态槽，避免吞掉其他扩展状态）。
     - 在 `municate_cmux_try_paste()` **执行粘贴前**，先用 `cmux read-screen --lines 12` 检查是否命中 `[cmux:dialog]` 或审批/表单关键词（`allow|approve|deny|permission|enter to confirm|\[y/N\]`）；命中则直接返回冲突并进入 60 秒 `cmux-municate-pending` 异步补投，绝不先尝试粘贴。
     - 遇到 `waiting on a question or dialog` 时，若命中 `[cmux:busy]`（或套壳专属运行态正则）且确认无弹窗、输入框为空，再执行 `--force` 投入套壳的排队队列（前提：已验证套壳支持生成期间排队且不打断当前回合与后台任务）。

3. **非直启路径（`--tab` / `--split`）的就绪探测与超时预算**
   - 套壳普遍存在“前端启动 + 底层 ACP 握手/冷启动”双重耗时，需通过 `ready_timeout` 放宽至 `45–60s`。
   - 就绪探测优先命中 `[cmux:idle]`，其次命中套壳底栏特征，避免硬编码原生 CLI 的 `? for shortcuts` 或 `> Auto mode:...`。
   - `cmux` 的 `new-split` / `new-surface` 也原生支持 `--command`，且 v2 socket 提供事件驱动的 `surface.wait_text_change`（`after_revision` + `timeout_ms`），可按本机 `cmux` 版本逐步替代 `boot_line` 粘贴与 `sleep` 轮询。

4. **非登录 Shell 的 `PATH` 优先级与环境变量穿透**
   - **关键坑点**：`cmux` 契约明确 `--env` 注入的环境变量在 `~/.zprofile` / `~/.zshrc` 之前生效；如果 `~/.zshrc` 中存在 `export PATH=...`，会覆盖 `cmux new-workspace --env "PATH=..."`！
   - **通用解法**：在 `--command` 内部显式前置所需二进制目录和 `cmux-municate` 所在目录，并用绝对路径 `exec` 启动。验证 `CMUX_SURFACE_ID` 及可选通道变量能透传到子进程。

5. **权限模式透传与命令放行**
   - 大多数 ACP 套壳不透传原生 CLI 的 `--mode`、`--settings`、`--dangerously-skip-permissions`。
   - 需要提前确认：① 执行模式通过哪个配置或命令控制；② 若依赖独立 `--settings` 放行 `command(cmux-municate)` 与 `command(cmux)`，换壳后只能把最小 `permissions.allow` 规则合入底层全局配置，**严禁整份合入 `toolPermission: "always-proceed"`** 破坏交互式审批保护；③ 若需多角色并发不同权限模式，通过套壳支持的配置目录环境变量（如 `PI_CODING_AGENT_DIR`）隔离。

6. **粘贴折叠、备用屏与长驻会话生命周期**
   - **保持路由 A 单行门铃 ≤ 200B**：天然避开现代 TUI 编辑器多行粘贴折叠成 `[paste #1 +N lines]` 的问题，换壳时不要放宽该阈值。
   - **优先启用备用屏（Alt-Screen）**：减少流式输出清滚回缓冲导致的闪烁与 `read-screen` 残影，同时留意中文 IME 候选窗在 `showHardwareCursor` 下的表现。
   - **长驻子会话（`callee`） 保活与续接**：`cmux-municate` 约定复审后保留 子会话，优先选择支持空闲自动释放子进程 + 下次消息 `session/resume` 续接的套壳（防下游 MCP refresh token 过期）；同时明确记录套壳在回滚/分叉/切模型后的续接限制。

---

## 3. 通用套壳上线前冒烟清单（7 项）

任意新套壳 Harness 切入日常使用前，按顺序完成以下 7 项实机核验：

1. **运行时、`PATH` 与环境变量穿透**：模拟非登录环境验证套壳二进制、底层运行时版本、`cmux-municate` 均首位命中；在套壳内跑 Shell 检查 `CMUX_SURFACE_ID` 和可选通道变量 `CMUX_MUNICATE_CHANNEL` / `CMUX_MUNICATE_STATE_DIR` 的透传。
2. **新工作区直启（有/无 `--task`）**：分别测带 `--task` 与不带 `--task` 的 `cmux-municate spawn --as <harness>`，确认模型与思考等级生效、首条门铃或问候语均不丢失。
3. **同工作区 `--tab` / `--split` 派生**：验证非直启路径就绪探测在冷启动窗口内不超时误报。
4. **4 态粘贴实测（空闲 / 忙碌 / 审批弹窗 / 输入框草稿）**：逐一实测 `cmux paste --submit` 真实返回；确认忙碌态精准 `--force` 排队且不打断当前任务，**审批弹窗与草稿态绝不误粘贴**而是挂出 `cmux-municate-pending` 并在解除后 60 秒内自动补投。
5. **长短文与回传**：分别发送 ≤ 200B 单行与 > 200B 多行消息，确认不触发多行粘贴折叠、能完整读取 `messages/<id>.md` 并正常 `cmux-municate answer`。
6. **异常参数与护栏回归**：传不支持的 `--mode` 确认明确报错；验证 `tests/run.sh` 全绿。
7. **关键交互能力底线**：验证多轮对话、审批弹窗、`ask_question`、中文 IME、以及**回滚（rewind）/ 分叉续接**是否满足日常开发刚需。

---

## 4. 具体套壳 / 壳+底座组合特殊处理清单

> 后续每评估或接入一种新套壳（如 `agy-tui` 等），按以下固定维度追加条目即可。

### 4.1 `agy-pi`（Pi 1.7.0 + `pi-antigravity-thin-client` 0.6.0 + `agy acp`）

- **当前状态**：第一段基础接入已实机打通并手测通过；**因 `agy acp` 缺乏 `rewind` RPC 暂缓第二、三段落地**。
- **本机已验证基线**：
  - 架构与运行时：Apple Silicon (`arm64`)、Node.js `v22.19.0`（`node:sqlite` 无 flag 最低要求 `≥ 22.19`）、`agy v1.5.22`、`cmux v0.65.2 (113)`；
  - Pi 与扩展：`@earendil-works/pi-coding-agent@1.7.0`（`~/.nvm/versions/node/v22.19.0/bin/pi`，`~/.zshenv` 幂等置前，保留原 cmux shim）；`~/.pi/agent/settings.json` 仅启用 `npm:pi-antigravity-thin-client@0.6.0`（无冲突 `pi-antigravity-bridge`），`~/.pi/agent/antigravity.json` 仅显式指定 `"agyBin": "~/.local/bin/agy"`；
  - 实测可用模型与备用屏：本机 `agy acp` 实际目录为 `antigravity/gemini-4-hydrogen`（支持 `low`/`medium`/`high`/`xhigh`）；Pi 1.7.0 全屏参数为 `--tui-mode fullscreen`（默认即全屏，无 `--alt` 参数）。
- **模型与参数映射特例**：
  - `harness_info` 推荐配置：`driver: "generic"`、`route: "cmux"`、`placement: "workspace"`、`backend_harness: "agy"`、`model_prefix: "antigravity/"`、`effort_flag: "--thinking"`、`initial_prompt_style: "positional"`、`ready_timeout: 60`；
  - 交互式携带首条任务必须用位置参数 `exec /abs/path/to/pi ... -- "$prompt"`，**严禁传 `-i` 或 `-p`**（`-p` 为 headless print 模式）；
  - 不接受 `agy` 原生的 `--effort` 与 `--mode`；单次派生不支持透传 `--mode`（`thin-client` 无 `PI_AGY_EXECUTION_MODE` 环境变量且 `agy acp` 不支持 `--mode`）。
- **权限与配置落点特例**：
  - `thin-client 0.4.0+` 默认继承 `~/.gemini/antigravity-cli/settings.json` 中的 `agentMode`，会话内用 `/agy agent-mode` 切换，单项目可用受信任项目的 `.pi/antigravity.json`（`agyExecutionMode`）覆盖，多角色并发隔离用 `PI_CODING_AGENT_DIR`；
  - `agy acp` **不接受 `--settings` 参数**，不可用 `PI_AGY_BIN` wrapper 附加 `--settings`；如需放行总线命令，仅将 `command(cmux-municate)` 与 `command(cmux)` 合入 `~/.gemini/antigravity-cli/settings.json` 的 `permissions.allow`，切忌合入 `toolPermission: "always-proceed"`。
- **粘贴、状态上报与弹窗特例**：
  - `thin-client` 原生支持非取消式 Steering Queue（运行中提交消息排队等本轮结束，不取消当前回合与后台任务，Esc 仍取消）；
  - Pi 状态扩展必须使用 **`ctx.ui.setStatus("cmux-state", "[cmux:idle|busy|dialog]")`**，禁止用 `setFooter()` 抢占整栏（否则会吞掉 `thin-client` 的 `agy ⏳ <count>` 状态并与后续自定义 footer 冲突）；
  - `pi-tui` `Editor` 超过 10 行粘贴会折叠为 `[paste #1 +N lines]`，路由 A 的 ≤ 200B 单行门铃天然规避。
- **生命周期、合规与暂缓雷区**：
  - **核心阻塞（当前暂缓原因）**：`agy acp` 无 `rewind`/`undo` RPC，`thin-client` 硬锁 `enableSqliteFork: false` 且禁历史回放，`/tree` 分叉或回滚后续写报 `RESUME_DIVERGED_REFUSED`；切模型或压缩后亦需 `/new`；
  - **合规与计费**：2026-12-01 Google Antigravity 新条款明确允许薄客户端包装未修改 `agy acp` 与跨 Harness 子代理调用（`thin-client 0.5.0+` 已对齐）；严禁安装 `pi-antigravity-bridge` 等重桥接，严禁传自定义 `--agent`（避开 `agy 1.5.17+` 4× 配额计费）；
  - **长驻友好**：`thin-client` 默认 30 分钟空闲释放 `agy acp`（`idleReleaseMinutes` / `PI_AGY_IDLE_RELEASE_MINUTES`），下次消息自动 `session/resume`，避免 MCP refresh token 过期。
- **重启后待落地清单（第二段 + 第三段候选）**：
  - **第二段（`cmux-municate` 适配）**：在 `bin/drivers/generic.sh` 补齐粘贴前主动弹窗保护；编写极简 Pi 状态扩展（`setStatus`）；更新 `config.json`、`SKILL.md` 与 `tests/run.sh` 回归用例；跑通第 3 节全部 7 项冒烟。
  - **第三段（TUI 布局改造候选，待重启用起来再裁剪）**：
    1. 底部快捷按钮与上下文进度条（`ctx.ui.setFooter()` + `MouseRegion`，须显式渲染 `footerData.getExtensionStatuses()` 并按 `width`/状态缓存；消费 `ctx.sessionManager.getBranch()` / `AssistantMessage.usage` 与扩展状态槽，不手写易碎的 `transcript.jsonl` 解析器）；
    2. 用户消息高可读性主题（低饱和深底、左侧锚点、OSC 133 提示词跳转）；
    3. 信息流精简与折叠（默认收起思考过程、长段工具输出限高与报错优先展开，按需移植 `cmux-municate` 6 条命令语义卡片）。
  - **备选 B 计划**：若重启后发现 `TuiAltScreen` 中文 IME 或长会话性能不理想，可直接评估纯 Rust 的 **`agy-tui`**（仍沿用本指南第 2 节通用底座）。
