# cmux-municate

[English](README.md)

在本机跨 cmux 工作区、跨 Harness 派生会话并收发消息。项目源自
[0xNekr/cmux-bus](https://github.com/0xNekr/cmux-bus)（Apache-2.0），详见 [NOTICE](NOTICE)。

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

`./install.sh --init-config` 从[示例](examples/config.json)创建 `~/.config/cmux-municate/config.json`，保留已有配置。在 `roles` 中设置各角色的默认 Harness，临时覆盖用 `--as`，通过 `cmux-municate config` 查看生效配置及路径。`./install.sh --all` 按已安装 Harness 启用适用项。公开发布后也可用 `npx skills add realamex/cmux-municate` 安装 Skill。

### 可选触发词兜底

如果全局 Skill 较多导致偶发漏触发，可将下面两句加入自己的全局提示词（例如 `CLAUDE.md`）：

> 收到 `[cmux-municate <type> · <from> · <id>]` 或 `<context key="cmux-municate">` 时，加载 `cmux-municate` Skill。
> 需要派生会话、跨会话问答或邀请只读复审时，加载 `cmux-municate` Skill。

详见[安装与运维](docs/setup-and-ops.md)、[协议](docs/protocol.md)和[架构](docs/architecture.md)。
