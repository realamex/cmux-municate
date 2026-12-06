# cmux-municate

[English](README.md)

面向 `cmux` 终端环境的轻量级、纯 CLI 多会话协作与消息工具，支持跨工作区、跨 Harness 派生子会话并收发消息，零仓库污染。项目源自 [0xNekr/cmux-bus](https://github.com/0xNekr/cmux-bus)（Apache-2.0），详见 [NOTICE](NOTICE)。

## 核心功能

- **跨 Harness、跨工作区协作**：用统一的 `cmux-municate` 入口打通 OpenCode、`agy`、Claude Code、Codex 及自定义终端 Harness；默认走单机全局通道跨工作区互通，也可用 `--channel <slug>` 隔离独立协作。
- **四动词极简协作流（`spawn` / `ask` / `answer` / `send`）**：一条 `spawn` 完成拉起子会话与投递首条简报，`ask` 发起独立问答或只读复审，`answer` 自动定位对端并幂等去重回复，`send` 发送单向通知。
- **默认人在回路门禁**：OpenCode 经 API 路由派生并锁定 `plan` 模式启动、复用已有工作区不产生冗余窗口；复审通过后保留会话承接跟进，仅在显式执行 `dismiss` 时清理。
- **单文件声明式配置**：通过 `~/.config/cmux-municate/config.json` 集中管理各角色默认 Harness、模型与驱动，支持 `--as` / `--model` 临时覆盖，用 `cmux-municate config` 一键查看生效配置。
- **零仓库污染与自维护注册表**：纯 Bash + `jq` + `cmux`，所有状态外置在 `~/.local/state/cmux-municate/`；支持首次使用懒登记、`roster --probe` 探活、过期自动清理与冷表按短名复活。

## 快速开始

依赖 `cmux`、`jq` 和 `bash`，并确保 `~/.local/bin` 在 `PATH` 中。

```bash
./install.sh
./install.sh --install-skills
cmux-municate spawn --role plan --task '复核当前改动' review
cmux-municate ask review '有阻塞吗？'
cmux-municate roster --probe
```

对端用 `cmux-municate answer <事件 ID> '…'` 回复。首次使用自动登记，默认跨工作区；需要隔离时用 `--channel <slug>`，回复时沿用该选项。`dismiss <短名>` 清理指定登记，默认保留 OpenCode 历史会话。

### Harness 设置

- **OpenCode**：运行 `./install.sh --install-opencode-ui` 安装必需的 [TUI 插件](integrations/opencode-tui/cmux-municate-ui/README.md)。在 `cli.json` 中启用 `"tabs": { "mode": "on" }`，并将 `"./tui-plugins/cmux-municate-ui"` 放在 `plugins` 末尾。
- **agy**：运行 `./install.sh --install-agy-hooks`，在 `~/.gemini/config/config.json` 中合并免审批规则：
  ```json
  {"userSettings":{"globalPermissionGrants":{"allow":["command(cmux-municate)"]}}}
  ```
- **Claude Code**：如需放行，向设置中合并：
  ```json
  {"permissions":{"allow":["Bash(cmux-municate *)"]}}
  ```

`./install.sh --init-config` 从[示例](examples/config.json)创建 `~/.config/cmux-municate/config.json`，保留已有配置。在 `roles` 中设置各角色的默认 Harness，临时覆盖用 `--as`，通过 `cmux-municate config` 查看生效配置及路径。`./install.sh --all` 按已安装 Harness 启用适用项。也可用 `npx skills add realamex/cmux-municate` 安装 Skill。

### 可选触发词兜底

如果全局 Skill 较多导致偶发漏触发，可将下面两句加入自己的全局提示词（例如 `CLAUDE.md`）：

> 收到 `[cmux-municate <type> · <from> · <id>]` 或 `<context key="cmux-municate">` 时，加载 `cmux-municate` Skill。
> 需要派生会话、跨会话问答或邀请只读复审时，加载 `cmux-municate` Skill。

## 详细文档

更多安装运维、协议与架构说明见 [`docs/`](docs/) 目录。
