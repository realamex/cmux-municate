# 安装与运维

## 安装

需要 `cmux`、`jq`、`bash`，以及至少一套可由命令行启动的 Harness。`~/.local/bin` 应在 `PATH` 中。`cmux` 需支持 `rpc system.tree`、`paste --submit` 和 `new-workspace --command/--env`（若支持 `reorder-workspace`，`route: "cmux"` 新派生工作区会自动重排至源会话正下方，不支持时静默降级）。

| 命令 | 行为 |
| --- | --- |
| `./install.sh` | 安装 `~/.local/bin/cmux-municate` 软链 |
| `./install.sh --install-skills` | 向已存在的 Claude、Gemini、OpenCode、`~/.agents` 目录挂载 Skill |
| `./install.sh --install-opencode-ui` | 挂载 OpenCode TUI 插件；手工启用 Tab 模式并把插件放在 `cli.json` 的 `plugins` 末尾 |
| `./install.sh --install-agy-hooks` | 安装 6 项 `agy` 生命周期 Hook，调用 `cmux-municate deliver --agy-hook` |
| `./install.sh --install-grok-hooks` | 安装 8 项 Grok Build 生命周期 Hook 至 `~/.grok/hooks/cmux-municate.json`，调用 `cmux-municate deliver --grok-hook` |
| `./install.sh --init-config` | 从 `examples/` 复制缺失的配置 |
| `./install.sh --all` | 按已安装的 Harness 执行适用步骤 |
| `./install.sh --uninstall` | 移除本仓库的软链与 Hook 节，保留配置和状态数据 |

OpenCode 需安装 [TUI 插件](../integrations/opencode-tui/cmux-municate-ui/README.md)，配置示例见 [`opencode-cli-snippet.json`](../examples/opencode-cli-snippet.json)。如果 TUI 没有自动加载修改，可执行 `/reload`。

`agy` 在 `~/.gemini/config/config.json` 合并权限放行：

```json
{
  "userSettings": {"globalPermissionGrants": {"allow": ["command(cmux-municate)"]}}
}
```

Claude Code 可在用户设置里合并：

```json
{
  "permissions": {"allow": ["Bash(cmux-municate *)"]}
}
```

Grok Build 运行 `./install.sh --install-grok-hooks` 安装忙时排队 Hook（与 cmux 自带 `cmux-session.json` 叠加生效，互不冲突）。建议在 `~/.grok/trusted_folders.toml` 中预先信任 `harness_info.grok.spawn_cwd`（例如固定 `~` 目录），避免首次拉起卡在目录信任弹窗；`launch` 可按需附带 `--no-memory --no-plan` 及 `--rules '...'` 以隔离跨会话记忆并固化检索角色纪律。如需默认扩大上下文窗口，可在 `roles.<role>.harnesses.grok` 配置 `context_window`（或 `harness_info.grok.default_context_window`，如 `"500k"`），`spawn` 保持位置参数直启并在注册后将 `/context-window <size>` 入队，待首个空闲窗口自动切换。

## 配置与排障

`cmux-municate config` 显示文件路径及深度合并后的配置。默认文件为 `${XDG_CONFIG_HOME:-~/.config}/cmux-municate/config.json`，可用 `CMUX_MUNICATE_CONFIG_FILE` 覆盖。`./install.sh --init-config` 将 [示例](../examples/config.json) 复制到该路径，已有文件保持原样。

- `default_role` 用于未指定 `--role` 的调用；内置默认是 `exec`。每个 `roles.<role>` 可设 `default_harness` 和 `harnesses.<name>` 的模型、模式等参数。Harness 按 `--as`、角色默认、`opencode` 的顺序选择；未定义的角色会告警并跳过角色参数。
- `harness_info.<name>` 定义 `launch`、路由、驱动和兜底参数。`launch` 可使用命令名、`~/` 开头的路径和固定启动参数；找不到最终选中的 Harness 时，命令会在创建会话前报错，并列出已安装的选项。
- 模型按 `--model`、OpenCode API 工具栏预设、角色模型、Harness 默认、CLI 自身默认的顺序选择。`--model default` 或 `--model -` 直接使用 CLI 默认。对于 OpenCode（`route: "api"`），命令行继续禁止 `--mode`，默认起步主代理为 `plan`；仅可在用户静态配置 `roles.<role>.harnesses.opencode.mode` 中为非编码角色（如 `research`）指定专用主代理（例如仅放行报告目录写权限的 `~/.config/opencode/agents/research.md`；建议在其中声明 `mode: primary` 与 `hidden: true`，既从 TUI Tab 轮换列表隐藏又不影响 API 派发，并配合角色静态 `model` 规避跨会话模型串用）。静态模型按当前起步模式读取 `models.<mode>`（回退 `model` / `models.plan`），Harness 默认按 `default_models.<mode>`（回退 `default_models.plan` / `default_model`）。`toolbar_preset` 缺省时按角色名查预设，字符串指定预设，`null` 跳过预设。未命中时使用静态模型；没有 `prompt-toolbar` 时，人工切换到 Build 由 OpenCode 的原生模型设置接管。
- `agy` 与 `grok` 静态角色模型不可用时会尝试 Harness 默认，再使用 CLI 默认；`agy` 配置 `<base>#<effort>` 时优先匹配基础 ID，未命中则自动匹配 `agy models` 中的 `<base>-<effort>` 并省略重复 `--effort`；`grok` 解析 `grok models` 输出中 `  - <id>` / `  * <id> (default)` 列表行校验模型 ID（命令失败时降级回 CLI 默认），并配合 `effort_flag`（`--reasoning-effort`）传递角色 `effort`。`--mode` 优先于角色 `mode` 和 Harness 的 `default_mode`；`default` 或 `-` 使用 CLI 自身模式。

配置文件存在但 JSON 语法无效时命令直接报错退出；修改后可用 `cmux-municate config` 核对最终生效值。

`cmux-municate roster --probe` 检查活跃登记（优先调 1 次无参 `opencode api session.list` 缓存，未命中回退 12 并发 `session.get`）；`roster --prune` 仅移除确认失效的登记。`dismiss --all-spawned` 管理本人派生的会话，只有显式 `--all-in-channel` 才扩大到当前通道的所有派生会话。`dismiss` 默认不删除 OpenCode 历史，并在活跃登记超过 30 条且距上次清理满 24 小时后自动执行一次兜底清理（清已关窗格，将空闲超 3 天或超 60 条 LRU 的无未闭合 `ask` 条目迁入上限 5000 条的 `archived.json` 供按短名自动复活）。

常用环境变量：`CMUX_MUNICATE_CHANNEL`、`CMUX_MUNICATE_STATE_DIR`、`CMUX_MUNICATE_CONFIG_FILE`、`CMUX_MUNICATE_STALE_DAYS`（默认 `3`）、`CMUX_MUNICATE_MAX_HOPS`（默认 `10`）、`CMUX_MUNICATE_INLINE_MAX_BYTES`（默认 `32768`）。

如果全局 Skill 较多导致偶发漏触发，可将下面两句加入 `CLAUDE.md` 等全局提示词：

> 收到 `[cmux-municate <type> · <from> · <id>]` 或 `<context key="cmux-municate">` 时，加载 `cmux-municate` Skill。
> 需要派生会话、跨会话问答或邀请只读复审时，加载 `cmux-municate` Skill。

## 验证

在 `<repo-dir>` 运行 `CMUX_MUNICATE_NO_ASYNC_NOTIFY=1 bash tests/run.sh`。实机冒烟用 `--channel smoke`：分别通过正式入口 `cmux-municate spawn` 派生 OpenCode 与 `agy` 会话、提问、由对端按事件 ID 回答、探活与结束登记。检查 OpenCode 活动卡片和 `[Jump]`，以及 `agy` 无权限弹窗阻塞。再在不同 cmux 工作区的两个会话中不带通道选项完成一次问答，验证全局默认通道。

### 实机冒烟纪律与核验要点

- **禁止绕行正式入口**：非人工明确授权，验收派生、模型预设、Tab 弹出与工作区复用时一律通过 `cmux-municate spawn` 触发，不得以裸 `opencode api session.create` 或手工 `cmux new-workspace` 替代。
- **诊断脚手架隔离与必回收**：若经人工授权需搭建临时 UI 诊断环境（如模拟 PTY 点击 `[Jump]`），工作区/标题须带 `[diag]` 前缀并走独立 `--channel`，测完当场关闭全部诊断工作区/窗格；交付报告中将「正式入口验证」与「诊断脚手架」分栏单列。
- **两条零侵入核验命令**：
  - 工作区无泄漏：在已有匹配 OpenCode TUI 时，比对正式 `cmux-municate spawn --as opencode` 前后的 `cmux rpc system.tree '{"all":true}' | jq -r '[.windows[].workspaces[].id] | sort'`，确认工作区 ID 集合一致；
  - 正式派生来源：抽查目标会话的 `opencode api session.get --param sessionID=<sid>`，核验 `.data.metadata["cmux-municate"].route == "api"` 以及实际模型与生效配置、工具栏预设和 CLI 参数的解析结果一致。
