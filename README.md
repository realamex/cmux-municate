# cmux-municate

[简体中文](README.zh-CN.md)

A lightweight, pure-CLI multi-session messaging and orchestration tool for terminal AI coding agents inside `cmux`. Spawn and coordinate sessions across workspaces and harnesses without polluting your repositories. Derived from [0xNekr/cmux-bus](https://github.com/0xNekr/cmux-bus) under Apache-2.0; see [NOTICE](NOTICE).

## Core features

- **Cross-harness & cross-workspace messaging:** Coordinate OpenCode, `agy`, Grok Build, Claude Code, Codex, and custom CLI harnesses through one `cmux-municate` entry point. Works across `cmux` workspaces on a default machine-wide channel, or isolate tasks with `--channel <slug>`.
- **Four-verb workflow (`spawn` / `ask` / `answer` / `send`):** Launch a child session with its initial brief in one step (`spawn`), open threaded Q&A or read-only review requests (`ask`), reply with automatic peer routing and idempotent deduplication (`answer`), or deliver one-way notices (`send`).
- **Human-in-the-loop by default:** OpenCode sessions launch over the API route locked to `plan` mode—reusing live workspaces without workspace leaks—and stay alive for follow-ups until you explicitly run `dismiss`.
- **Single-file declarative config:** Configure per-role default harnesses, models, and drivers in `~/.config/cmux-municate/config.json`, override per call with `--as` / `--model`, and inspect effective settings via `cmux-municate config`.
- **Zero repo pollution & self-maintaining registry:** Pure Bash + `jq` + `cmux`, storing all state externally under `~/.local/state/cmux-municate/` with lazy registration, `roster --probe` liveness checks, automatic stale pruning, and archive revival.

## Intended workflow

Keep a primary **Coordinator / Planning session** (in `agy`, Claude Code, or OpenCode) focused on architecture, reviews, and decisions, while dispatching execution or analysis sessions across `cmux` workspaces and harnesses:

- **Execution loop:** Run `cmux-municate spawn --role exec` to launch a worker in `plan` mode with its cold-start brief. The worker verifies current state and uses `ask` for ambiguities or 3-round blockers; once you switch it to `build` and authorize, it implements, self-checks, and sends a final `ask` for read-only review.
- **Ongoing follow-up:** Sessions stay registered after review so you can continue sending incremental notices (`send`) or follow-up questions (`ask`), and run `dismiss <name>` only when the task is completely finished.

```mermaid
flowchart TD
    M["Primary Session<br/>(agy / Claude / OpenCode)"] -->|"spawn --role exec<br/>(cross-workspace / harness)"| W["Worker Session (plan mode)"]
    W -->|"Ambiguity or 3-round blocker: ask"| M
    M -->|"answer"| W
    W --> G{"Human switches to Build<br/>and authorizes"}
    G -->|"Self-check passed:<br/>ask for read-only review"| M
    M -->|"answer (approve / stop)"| W
    W --> D["Keep alive for follow-ups<br/>dismiss when done"]
```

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
- **Grok Build:** Run `./install.sh --install-grok-hooks` to install busy-queue lifecycle hooks into `~/.grok/hooks/cmux-municate.json`, and trust the configured `spawn_cwd` (for example `~`) in `~/.grok/trusted_folders.toml`.
- **Claude Code:** Merge the following into your settings if you want to allow the CLI:
  ```json
  {"permissions":{"allow":["Bash(cmux-municate *)"]}}
  ```

Use `./install.sh --init-config` to create `~/.config/cmux-municate/config.json`
from the [example](examples/config.json) without overwriting an existing file.
Set each role's default Harness in `roles`, use `--as` for a one-off override,
and run `cmux-municate config` to inspect the effective settings and file path.
`./install.sh --all` enables the options applicable to installed harnesses.
The Skill also supports `npx skills add realamex/cmux-municate`.

### Optional Skill trigger fallback

If a large Skill catalog occasionally hides the description, add these lines to
your global prompt file (for example, `CLAUDE.md`):

> Load the `cmux-municate` Skill when receiving `[cmux-municate <type> · <from> · <id>]` or `<context key="cmux-municate">`.
> Load the Skill to spawn sessions, exchange questions and answers, or request a read-only review.

## Documentation

Sorry—due to limited time and energy, I do not maintain multi-language translations for the other docs. All detailed documentation in [`docs/`](docs/) is written in Chinese; please use an AI tool to translate it as needed.
