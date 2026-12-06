# cmux-municate

[简体中文](README.zh-CN.md)

Local session messaging across cmux workspaces and agent harnesses. Derived from
[0xNekr/cmux-bus](https://github.com/0xNekr/cmux-bus) under Apache-2.0; see [NOTICE](NOTICE).

## Quick start

Requires `cmux`, `jq`, and `bash`. Keep `~/.local/bin` on `PATH`.

```bash
./install.sh
./install.sh --install-skills
cmux-municate spawn --role plan --task "Review the current changes" review
cmux-municate ask review "Any blockers?"
cmux-municate roster --probe
```

The recipient runs `cmux-municate answer <event-id> "…"`. Registration is lazy;
use `--channel <slug>` for an isolated conversation, and repeat it when replying.
`dismiss <name>` explicitly tears down the selected registration. OpenCode
sessions stay in history unless explicitly deleted.

### Harness setup

- **OpenCode:** Install the required [TUI integration](integrations/opencode-tui/cmux-municate-ui/README.md)
  with `./install.sh --install-opencode-ui`. Enable `"tabs": { "mode": "on" }`
  in `cli.json` and append `"./tui-plugins/cmux-municate-ui"` to `plugins`.
- **agy:** Run `./install.sh --install-agy-hooks`. Merge the following into your
  `~/.gemini/config/config.json` to let the receiving agent answer without a prompt:
  ```json
  {"userSettings":{"globalPermissionGrants":{"allow":["command(cmux-municate)"]}}}
  ```
- **Claude Code:** Merge the following into your settings if you want to allow the CLI:
  ```json
  {"permissions":{"allow":["Bash(cmux-municate *)"]}}
  ```

Use `./install.sh --init-config` to create `~/.config/cmux-municate/config.json`
from the [example](examples/config.json) without overwriting an existing file.
Set each role's default Harness in `roles`, use `--as` for a one-off override,
and run `cmux-municate config` to inspect the effective settings and file path.
`./install.sh --all` enables the options applicable to installed harnesses.
The Skill also supports `npx skills add realamex/cmux-municate` once published.

### Optional Skill trigger fallback

If a large Skill catalog occasionally hides the description, add these lines to
your global prompt file (for example, `CLAUDE.md`):

> Load the `cmux-municate` Skill when receiving `[cmux-municate <type> · <from> · <id>]` or `<context key="cmux-municate">`.
> Load the Skill to spawn sessions, exchange questions and answers, or request a read-only review.

See the [setup guide](docs/setup-and-ops.md), [protocol](docs/protocol.md), and
[architecture](docs/architecture.md) (Chinese).
