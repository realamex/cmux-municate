# cmux-municate UI for OpenCode

Run `./install.sh --install-opencode-ui` from the repository root. In OpenCode's
`cli.json`, set `"tabs": { "mode": "on" }` and append
`"./tui-plugins/cmux-municate-ui"` as the last entry in `plugins`. Use `/reload`
if the TUI has not picked up the change. The plugin opens spawned sessions in tabs and provides
activity card data, including `[Jump]` when a receipt points to a session.

The optional `prompt-toolbar` and `grok-style-activities` integrations use
`Symbol.for("opencode.tui.prompt-toolbar")` and
`Symbol.for("opencode.tui.grok-style-activities")`. Without those plugins no
toolbar preset is applied and OpenCode keeps its normal activity display.
