#!/usr/bin/env bash
set -euo pipefail
# Modified from 0xNekr/cmux-bus (Apache-2.0) by realamex, 2026.
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
export HOME="$scratch/home" XDG_STATE_HOME="$scratch/state" XDG_CONFIG_HOME="$scratch/config"
export CMUX_MUNICATE_CONFIG_FILE="$scratch/config.json"
export API_LOG="$scratch/api" PASTE_LOG="$scratch/paste" WORKSPACE_LOG="$scratch/workspace"
export CMUX_LOG="$scratch/cmux-log"
export CMUX_WORKSPACE_ID=aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
export SOURCE_WINDOW=cccccccc-cccc-cccc-cccc-cccccccccccc
export CMUX_SURFACE_ID=11111111-1111-1111-1111-111111111111
export CALLEE=22222222-2222-2222-2222-222222222222
export CALLEE_2=33333333-3333-3333-3333-333333333333
export DIRECT=44444444-4444-4444-4444-444444444444
export CHILD_WORKSPACE=bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb
export AGENT_SPAWN_SETTLE=0 CMUX_MUNICATE_NO_ASYNC_NOTIFY="${CMUX_MUNICATE_NO_ASYNC_NOTIFY:-1}"
unset CMUX_MUNICATE_STATE_DIR CMUX_MUNICATE_CHANNEL OPENCODE_SESSION_ID AGENT_OPENCODE_BIN_CACHE
mkdir -p "$HOME" "$scratch/bin" "$scratch/work"
mkdir -p "$XDG_CONFIG_HOME/opencode"
export OPENCODE_CONFIG_DIR="$XDG_CONFIG_HOME/opencode"
printf '%s\n' '{"plugins":[{"package":"fixture/prompt-toolbar","options":{"presets":[{"id":"exec","plan":{"providerID":"fixture","modelID":"default"}}]}}]}' > "$OPENCODE_CONFIG_DIR/cli.json"
export PATH="$scratch/bin:$repo/bin:$PATH"
export BUS="$XDG_STATE_HOME/cmux-municate/default"
cat > "$scratch/bin/cmux" <<'CMUX'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CMUX_LOG"
case "$1" in
    rpc)
        if [ "$2" = surface.catalog ]; then
            [ -n "${CMUX_FIXTURE_CATALOG:-}" ] || exit 1
            cat "$CMUX_FIXTURE_CATALOG"; exit
        fi
        if [ -n "${CMUX_FIXTURE_TREE:-}" ]; then cat "$CMUX_FIXTURE_TREE"; exit; fi
        child=""; [ ! -s "$WORKSPACE_LOG" ] || child="$CHILD_WORKSPACE"
        jq -nc --arg ws "${CMUX_FIXTURE_WORKSPACE:-$CMUX_WORKSPACE_ID}" --arg child "$child" \
            --arg window "$SOURCE_WINDOW" --arg child_window "${CMUX_FIXTURE_CHILD_WINDOW:-$SOURCE_WINDOW}" \
            --arg tty "${OPENCODE_TEST_TTY:-}" --arg a 11111111-1111-1111-1111-111111111111 \
            --arg b "$CALLEE" --arg c "$CALLEE_2" --arg d "$DIRECT" '
            {windows:[{id:$window,workspaces:[{id:$ws,ref:"workspace:1",title:"fixture",panes:[{surfaces:
                ([$a,$b,$c,$d] | to_entries | map({id:.value,ref:("surface:"+((.key+1)|tostring)),type:"terminal"} +
                    (if .key == 0 and $tty != "" then {tty:$tty} else {} end)) |
                 map(select($child == "" or .id != $c)))}]}]}]} |
            if $child == "" then . else
                {id:$child,ref:"workspace:2",title:"child",panes:[{surfaces:[{id:$c,ref:"surface:3",type:"terminal"}]}]} as $workspace |
                if $window == $child_window then .windows[0].workspaces += [$workspace]
                else .windows += [{id:$child_window,workspaces:[$workspace]}] end
            end'
        ;;
    identify) echo '{"caller":{"pane_ref":"pane:1"}}';;
    new-surface|new-split) echo surface:3;;
    new-workspace) printf '%s\n' "$@" > "$WORKSPACE_LOG"; echo workspace:2;;
    reorder-workspace)
        if [ "${FAIL_REORDER_WORKSPACE:-0}" = 1 ]; then
            echo 'Unknown command: reorder-workspace' >&2
            exit 1
        fi
        ;;
    paste)
        [ "${FAIL_PASTE:-0}" = 0 ] || exit 1
        if [ "${GROK_DRAFT:-0}" = 1 ]; then
            echo 'holds text someone is typing' >&2; exit 1
        fi
        jq -nc --arg address "$3" --arg text "${@: -1}" '{address:$address,text:$text}' >> "$PASTE_LOG"; echo OK;;
    read-screen)
        if [ "${GROK_SCREEN:-0}" = 1 ]; then
            draft=""; cancel=""
            if [ "${GROK_SCREEN_PLACEHOLDER:-0}" = 1 ]; then draft='Build anything'; fi
            if [ "${GROK_SCREEN_DRAFT:-0}" = 1 ]; then draft='draft'; fi
            if [ "${GROK_SCREEN_BUSY:-0}" = 1 ]; then cancel='Ctrl+c:cancel │ '; fi
            printf '%s\n' '╭────╮' "│ ❯ $draft │" '╰──── Grok 4.7 Fast (medium) · default ─╯' "Shift+Tab:mode │ ${cancel}Ctrl+.:shortcuts"
            exit 0
        fi
        if [ "${AGY_DIALOG:-0}" = 1 ]; then echo '[cmux:dialog]'; fi
        printf '%s\n' '──────────' '> ' '──────────' 'auto · ready'
        ;;
    close-surface)
        if [ "${CLOSE_LAST_SURFACE:-0}" = 1 ]; then
            echo 'invalid_state: Cannot close the last surface' >&2
            exit 1
        fi
        ;;
    close-workspace)
        if [ "${FAIL_CLOSE_WORKSPACE:-0}" = 1 ]; then
            echo 'Error: confirmation_required: workspace busy' >&2
            exit 1
        fi
        printf '%s\n' "$@" > "$WORKSPACE_LOG"
        ;;
    rename-tab|set-status|clear-status|notify) :;;
    *) exit 1;;
esac
CMUX
cat > "$scratch/bin/opencode" <<'OC'
#!/usr/bin/env bash
set -eu
[ "$1" = api ]; action="$2"; shift 2
sid="" payload=null
while [ "$#" -gt 0 ]; do
    case "$1" in --param) case "$2" in sessionID=*) sid="${2#sessionID=}";; esac;; --data) payload="$2";; esac
    shift 2
done
jq -nc --arg action "$action" --arg sid "$sid" --argjson payload "$payload" '{action:$action,sid:$sid,payload:$payload}' >> "$API_LOG"
case "$action" in
    session.create) jq -nc --arg sid "${FAKE_CREATED:-ses_callee123456}" '{data:{id:$sid}}';;
    session.list) if [ -n "${FAKE_SESSIONS:-}" ]; then printf '%s\n' "$FAKE_SESSIONS"; else echo '{"data":[]}'; fi;;
    session.get)
        if [ "${TRACK_PROBES:-0}" = 1 ]; then
            sleep 1
            printf '%s\n' '{"action":"probe.finished"}' >> "$API_LOG"
        fi
        case "$sid" in
            ses_dead*) echo 'HTTP 404 Not Found'; exit 1;;
            ses_unknown*) printf '%s\n' '{"unexpected":true}'; exit 0;;
        esac
        jq -nc --arg sid "$sid" '{data:{id:$sid,title:$sid,time:{}}}'
        ;;
    experimental.session.instructions.entry.put)
        [ ! -d "$BUS/registry.lock" ] || exit 8
        [ ! -d "${CMUX_MUNICATE_STATE_DIR:-$BUS}/registry.lock" ] || exit 8
        [ "${FAIL_CONTEXT:-0}" = 0 ] || exit 9
        ;;
    experimental.session.instructions.entry.list) jq -nc --arg bus "${FAKE_CONTEXT:-$BUS}" '{data:[{key:"cmux-municate",value:{bus_dir:$bus}}]}';;
    session.prompt|session.remove) :;;
    *) exit 2;;
esac
OC
cat > "$scratch/bin/agy" <<'AGY'
#!/usr/bin/env bash
case "$1" in
    models) printf 'available\tAvailable\nfamily-medium\tFamily (Medium)\n';;
    -i) printf '%s' "$2" > "$INITIAL_PROMPT_LOG";;
    *) exit 2;;
esac
AGY
cat > "$scratch/bin/grok" <<'GROK'
#!/usr/bin/env bash
if [ "$1" = models ]; then
    case "${GROK_CATALOG:-ok}" in
        fail) echo '  - grok-fixture'; exit 1;;
        empty) exit 0;;
        banner) echo 'Default model: grok-fixture'; exit 0;;
    esac
    printf 'Default model: not-a-model\nAvailable models:\n  - grok-fixture\n  * grok-default (default)\n'
else
    printf '%s\n' "$@" > "$INITIAL_PROMPT_LOG"
fi
GROK
cat > "$scratch/bin/ps" <<'PS'
#!/usr/bin/env bash
if [ -z "${OPENCODE_TEST_TTY:-}" ]; then exec /bin/ps "$@"; fi
[ "$*" = '-eo pid=,tty=,args=' ] || exit 2
printf '123 %s opencode --session ses_existing %s\n' "$OPENCODE_TEST_TTY" "$HOME"
PS
chmod +x "$scratch/bin/"*
ln -s "$repo/bin/cmux-municate" "$scratch/bin/init-via-link"
fail() { echo "not ok - $*" >&2; exit 1; }
expect_exit() {
    local expected="$1" actual=0; shift
    "$@" > "$scratch/error" 2>&1 || actual=$?
    [ "$expected" = "$actual" ] || { cat "$scratch/error"; fail "expected $expected, got $actual: $*"; }
}
for subcommand in spawn ask answer send roster dismiss inbox thread init config; do
    cmux-municate "$subcommand" --help >/dev/null 2>&1 || fail "help failed for $subcommand"
done
cd "$scratch/work"
git init -q
init-via-link init caller >/dev/null
CMUX_SURFACE_ID="$CALLEE" cmux-municate init --no-files callee >/dev/null
[ -z "$(git status --porcelain --untracked-files=all)" ] && [ ! -e .agents ] && [ ! -e AGENTS.md ] && [ ! -e .gitignore ] || fail 'default init touched repository'
cmux-municate --channel isolated init isolated >/dev/null
cmux-municate init --state-dir "$scratch/explicit" explicit >/dev/null
[ -f "$scratch/explicit/sessions.json" ] && [ -f "$XDG_STATE_HOME/cmux-municate/channels/isolated/sessions.json" ]
CMUX_WORKSPACE_ID="$CHILD_WORKSPACE" cmux-municate roster --json | jq -e --arg bus "$BUS" '.bus_dir == $bus' >/dev/null
echo 'ok - single entry, global channel, named channel and explicit state directory'

ask="$(cmux-municate ask callee -- '--review')"
CMUX_SURFACE_ID="$CALLEE" cmux-municate inbox --json | jq -e --arg id "$ask" 'length == 1 and .[0].last.id == $id' >/dev/null
expect_exit 2 env CMUX_SURFACE_ID="$CALLEE" cmux-municate send user answer --ref "$ask" wrong
answer="$(CMUX_SURFACE_ID="$CALLEE" cmux-municate send caller answer --ref "$ask" -- '--accepted')"
[ "$(CMUX_SURFACE_ID="$CALLEE" cmux-municate answer "$answer" repeated)" = "$answer" ]
CMUX_SURFACE_ID="$CALLEE" cmux-municate inbox --json | jq -e 'length == 0' >/dev/null
cmux-municate thread --json "$answer" | jq -e 'map(.type) == ["ask","answer"] and .[0].body == "--review" and .[1].body == "--accepted"' >/dev/null
cmux-municate send callee send 'short note' >/dev/null
cmux-municate send user block 'needs human' >/dev/null
jq -se 'map([.type,.status]) == [["ask","open"],["answer","done"],["send","done"],["block","blocked"]] and all(.[]; keys == ["body","cwd","from","id","ref","status","to","ts","type"])' "$BUS/bus.jsonl" >/dev/null
race_id="$(cmux-municate ask callee 'concurrent reply')"
CMUX_SURFACE_ID="$CALLEE" cmux-municate answer "$race_id" first > "$scratch/answer-1" &
first=$!
CMUX_SURFACE_ID="$CALLEE" cmux-municate answer "$race_id" second > "$scratch/answer-2" &
second=$!
wait "$first" "$second"
cmp "$scratch/answer-1" "$scratch/answer-2"
jq -se --arg id "$race_id" '[.[] | select(.type == "answer" and .ref == $id)] | length == 1' "$BUS/bus.jsonl" >/dev/null
echo 'ok - native event schema, answer routing, dedupe, inbox and thread'

reply() { CMUX_SURFACE_ID="$CALLEE" cmux-municate answer "$@"; }
callee_inbox() { CMUX_SURFACE_ID="$CALLEE" cmux-municate inbox --json; }
append_old_answer() {
    jq -c --arg id "$1" --arg ref "$2" --arg ask "$3" '
        select(.id == $ask) | . + {id:$id,ref:$ref,from:.to,to:.from,type:"answer",status:"done",body:"legacy reply"}
    ' "$BUS/bus.jsonl" > "$scratch/legacy-answer"
    cat "$scratch/legacy-answer" >> "$BUS/bus.jsonl"
}
root_id="$(cmux-municate send callee 'shared thread')"
ask_one="$(cmux-municate ask callee --ref "$root_id" first)"
reply_one="$(reply "$ask_one" 'first reply')"
ask_two="$(cmux-municate ask callee --ref "$root_id" second)"
reply_two="$(reply "$ask_two" 'second reply')"
[ "$reply_one" != "$reply_two" ]
cmux-municate thread --json "$root_id" | jq -e --arg one "$ask_one" --arg two "$ask_two" '
    map(.type) == ["send","ask","answer","ask","answer"] and .[2].ref == $one and .[4].ref == $two' >/dev/null
callee_inbox | jq -e 'length == 0' >/dev/null
expect_exit 1 cmux-municate answer "$reply_one" reversed
expect_exit 1 reply "$root_id" invalid
[ "$(reply "$ask_two" 'second reply' 2> "$scratch/receipt")" = "$reply_two" ]
grep -Fxq "answer -> caller ($reply_two) duplicate" "$scratch/receipt"
grep -Fq 'skipped delivery' "$scratch/receipt"
! grep -q 'saved body was not updated' "$scratch/receipt" || fail 'equal body warned'
[ "$(reply "$ask_two" 'changed reply' 2> "$scratch/receipt")" = "$reply_two" ]
grep -Fq 'saved body was not updated' "$scratch/receipt"

chain_ask="$(cmux-municate ask callee 'chain root')"
chain_next="$(cmux-municate ask callee --ref "$chain_ask" 'parallel child of root ask')"
chain_reply="$(reply "$chain_ask" 'chain reply')"
callee_inbox | jq -e --arg id "$chain_next" 'map(.last.id) == [$id]' >/dev/null
chain_next_reply="$(reply "$chain_next" 'chain second reply')"
chain_third="$(cmux-municate ask callee --ref "$chain_reply" 'linked to an answer')"
chain_third_reply="$(reply "$chain_third" 'chain third reply')"
for delivered in "$reply_one" "$reply_two" "$chain_reply" "$chain_next_reply" "$chain_third_reply"; do
    jq -se --arg id "$delivered" '[.[] | select(.text | contains(" · " + $id + "]"))] | length == 1' "$PASTE_LOG" >/dev/null
done

retry_ask="$(cmux-municate ask callee 'delivery retry')"
cp "$BUS/bus.jsonl" "$scratch/before-answer"
expect_exit 1 reply --redeliver "$retry_ask"
expect_exit 2 reply --redeliver "$retry_ask" extra
cmp "$scratch/before-answer" "$BUS/bus.jsonl"
expect_exit 1 env FAIL_PASTE=1 CMUX_SURFACE_ID="$CALLEE" cmux-municate answer "$retry_ask" 'saved reply'
grep -Fq 'was saved but not delivered; retry with:' "$scratch/error"
retry_answer="$(jq -s -r 'last.id' "$BUS/bus.jsonl")"
cp "$BUS/bus.jsonl" "$scratch/before-redeliver"
[ "$(reply --redeliver "$retry_ask")" = "$retry_answer" ]
cmp "$scratch/before-redeliver" "$BUS/bus.jsonl"
jq -se --arg id "$retry_answer" 'any(.[]; (.text | contains($id) and endswith("\nsaved reply")))' "$PASTE_LOG" >/dev/null
echo 'ok - per-ask routing and delivery, chained asks, retry safeguards and redelivery'

long="$(printf '中%.0s' {1..80})"
long_id="$(cmux-municate send callee send "$long")"
jq -se --arg id "$long_id" '[.[]|select(.text|contains($id))][0].text | split("\n") | length == 3 and (.[1]|length)==51 and (.[2]|contains("完整正文"))' "$PASTE_LOG" >/dev/null
[ "$(cat "$BUS/messages/$long_id.md")" = "$long" ]
jq -se 'any(.[]; .text | endswith("\nshort note"))' "$PASTE_LOG" >/dev/null

touch "$scratch/harnesses.json" "$scratch/profiles.json"
cmux-municate config 2> "$scratch/config-warning" | jq -e --arg file "$CMUX_MUNICATE_CONFIG_FILE" '
    .config_file == $file and .default_role == "exec" and
    (.harness_info | keys == ["agy","claude","codex","grok","opencode","opencode-pane"])
' >/dev/null
[ "$(grep -c 'legacy harnesses.json or profiles.json' "$scratch/config-warning")" -eq 1 ]
printf '%s\n' '{bad JSON' > "$CMUX_MUNICATE_CONFIG_FILE"
expect_exit 1 cmux-municate config
grep -Fq "invalid JSON config: $CMUX_MUNICATE_CONFIG_FILE" "$scratch/error"
expect_exit 1 cmux-municate spawn invalid-config
expect_exit 1 cmux-municate init invalid-config

# Portable defaults contain no OpenCode models; inject inherited model fields to
# exercise normalization of both forms without adding production-only defaults.
(
    AGENT_CMD='config fixture' AGENT_BIN_DIR="$repo/bin"
    . "$AGENT_BIN_DIR/lib/core.sh"
    agent_config_builtin() {
        jq -n '{default_role:"exec", roles:{
            exec:{default_harness:"opencode",harnesses:{opencode:{models:{plan:"fixture/old",build:"fixture/build"},effort:"low"}}},
            plan:{harnesses:{opencode:{model:"fixture/old"}}}
        }, harness_info:{
            opencode:{launch:"opencode",default_models:{plan:"fixture/old",build:"fixture/build"}},
            other:{default_model:"fixture/old"}
        }}'
    }
    printf '%s\n' '{"roles":{"exec":{"harnesses":{"opencode":{"model":"fixture/only","toolbar_preset":null}}},"plan":{"harnesses":{"opencode":{"models":{"plan":"fixture/new"}}}}},"harness_info":{"opencode":{"default_model":"fixture/only"},"other":{"default_models":{"plan":"fixture/new"}}}}' > "$CMUX_MUNICATE_CONFIG_FILE"
    agent_config_load_json | jq -e '
        .roles.exec.default_harness == "opencode" and
        .roles.exec.harnesses.opencode == {model:"fixture/only",effort:"low",toolbar_preset:null} and
        .roles.plan.harnesses.opencode == {models:{plan:"fixture/new"}} and
        .harness_info.opencode == {launch:"opencode",default_model:"fixture/only"} and
        .harness_info.other == {default_models:{plan:"fixture/new"}}
    ' >/dev/null
)
printf '%s\n' '{"default_role":"Team.exec","roles":{"Team.exec":{"default_harness":"custom"},"unavailable":{"default_harness":"not-installed"}},"harness_info":{"custom":{"driver":"generic","route":"cmux","launch":"fixture-cli --fixed","default_model":"custom-model","model_flag":"--engine","initial_prompt_style":"paste"},"not-installed":{"launch":"missing-municate-fixture"},"agy":{"default_model":"missing"}}}' > "$CMUX_MUNICATE_CONFIG_FILE"
cmux-municate config 2> "$scratch/config-warning" | jq -e '
    .roles["Team.exec"].default_harness == "custom" and .roles.exec.default_harness == "opencode" and
    .harness_info.agy.default_model == "missing" and .harness_info.agy.placement == "workspace"
' >/dev/null
[ ! -s "$scratch/config-warning" ]
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$scratch/bin/fixture-cli"
chmod +x "$scratch/bin/fixture-cli"
expect_exit 2 cmux-municate spawn --as opencode --route cmux invalid
grep -q opencode-pane "$scratch/error"
expect_exit 2 cmux-municate spawn --as custom Invalid
expect_exit 2 cmux-municate spawn --as custom --dir diagonal invalid-dir
expect_exit 2 cmux-municate spawn --as custom --ready-timeout soon invalid-timeout
expect_exit 2 cmux-municate spawn --role 'bad role' invalid-role
expect_exit 2 cmux-municate send callee send --unknown-flag 'test message'
expect_exit 2 cmux-municate send callee send --status invalid 'test message'
echo 'ok - invalid spawn and send arguments exit 2'
cmux_calls="$(wc -l < "$CMUX_LOG")"
expect_exit 1 cmux-municate spawn --role unavailable unavailable-callee
grep -q "Harness 'not-installed' is not installed" "$scratch/error"
grep -qx '  custom' "$scratch/error"
grep -q -- '--as <harness>' "$scratch/error"
grep -Fq ".roles[\"unavailable\"].default_harness in $CMUX_MUNICATE_CONFIG_FILE" "$scratch/error"
[ "$(wc -l < "$CMUX_LOG")" = "$cmux_calls" ] && [ ! -e "$BUS/unavailable-callee.spawn.lock" ]
cmux-municate spawn --task '--scope' custom-callee
jq -e '.meta["custom-callee"] | .harness == "custom" and .caller == "caller" and .route == "cmux"' "$BUS/sessions.json" >/dev/null
jq -se 'any(.[]; .text | contains("fixture-cli --fixed --engine custom-model")) and any(.[]; .text | endswith("\n--scope"))' "$PASTE_LOG" >/dev/null
cmux-municate dismiss --keep-pane custom-callee >/dev/null
cmux-municate spawn --profile=Team.exec --no-say legacy-callee >/dev/null
jq -e '.meta["legacy-callee"].harness == "custom"' "$BUS/sessions.json" >/dev/null
cmux-municate dismiss --keep-pane legacy-callee >/dev/null
echo 'ok - single config merge, legacy reminder and alias, default role, missing Harness and generic dispatch'

expect_workspace_placement() {
    local name="$1" expected="$2"; shift 2
    local log="$scratch/$name.cmux" state="$scratch/$name.state"
    CMUX_LOG="$log" WORKSPACE_LOG="$scratch/$name.workspace" CMUX_FIXTURE_WORKSPACE="$CMUX_WORKSPACE_ID" \
        env "$@" cmux-municate --state-dir "$state" spawn --as custom --new-workspace --no-say "$name" \
        > "$scratch/$name.stdout" 2> "$scratch/$name.stderr"
    grep -Fxq "cmux-municate spawn: $name -> $CALLEE_2" "$scratch/$name.stdout"
    [ ! -s "$scratch/$name.stderr" ] || fail "$name emitted stderr"
    jq -e --arg name "$name" --arg surface "$CALLEE_2" '
        .sessions[$name] == $surface and .meta[$name].route == "cmux"' "$state/sessions.json" >/dev/null
    if [ "$expected" = reorder ]; then
        [ "$(grep '^reorder-workspace ' "$log")" = "reorder-workspace --workspace $CHILD_WORKSPACE --after $CMUX_WORKSPACE_ID" ] ||
            fail "$name did not reorder exactly once using workspace UUIDs"
    else
        ! grep -q '^reorder-workspace ' "$log" || fail "$name unexpectedly reordered a workspace"
    fi
}
expect_workspace_placement placement-same-window reorder
expect_workspace_placement placement-surface-first reorder CMUX_SURFACE_ID=surface:1 CMUX_WORKSPACE_ID="$CHILD_WORKSPACE"
expect_workspace_placement placement-fallback reorder CMUX_SURFACE_ID=surface:99
expect_workspace_placement placement-window-id skip CMUX_SURFACE_ID=surface:99 CMUX_WORKSPACE_ID="$SOURCE_WINDOW"
expect_workspace_placement placement-cross-window skip CMUX_FIXTURE_CHILD_WINDOW=dddddddd-dddd-dddd-dddd-dddddddddddd
expect_workspace_placement placement-self skip CMUX_SURFACE_ID=surface:99 CMUX_WORKSPACE_ID="$CHILD_WORKSPACE"
expect_workspace_placement placement-legacy reorder FAIL_REORDER_WORKSPACE=1
echo 'ok - workspace placement, source precedence, same-window guard, and silent legacy fallback'

: > "$API_LOG"
WORKSPACE_LOG="$scratch/oc-workspace" cmux-municate spawn --as opencode --role exec --model fixture/model --task '--api task' oc-callee
jq -se --arg home "$(cd "$HOME" && pwd -P)" 'map(.action) == ["session.create","experimental.session.instructions.entry.put","session.prompt"] and
    .[0].payload.location.directory == $home and
    .[0].payload.agent == "plan" and .[0].payload.metadata["cmux-municate"].route == "api" and
    .[0].payload.metadata["cmux-municate"].profile == null and .[1].payload.value.route == "api" and
    (.[2].payload.text | endswith("\n\n--api task")) and .[2].payload.delivery == "queue"' "$API_LOG" >/dev/null
diff -u <(printf '%s\n' new-workspace --name OpenCode --cwd "$(cd "$HOME" && pwd -P)" --focus false --command \
    "$(printf '%q --session %q' "$scratch/bin/opencode" ses_callee123456)") "$scratch/oc-workspace"
WORKSPACE_LOG="$scratch/oc-reuse" OPENCODE_TEST_TTY=ttys999 FAKE_CREATED=ses_reuse123456 \
    cmux-municate spawn --as opencode --no-say oc-reuse >/dev/null
[ ! -e "$scratch/oc-reuse" ] || fail 'created a workspace despite a matching OpenCode TUI'
cmux-municate dismiss --delete-session oc-reuse >/dev/null
echo 'ok - OpenCode home location, isolated fallback workspace and live TUI reuse'
: > "$API_LOG"
cmux-municate roster --json | jq -e --arg a "$CMUX_SURFACE_ID" '.my_address == $a and any(.sessions[]; .name == "oc-callee" and .route == "api" and .address == "opencode:ses_callee123456" and .harness == "opencode" and .caller == "caller" and .live == null)' >/dev/null
[ ! -s "$API_LOG" ]
cmux-municate roster --json oc-callee | jq -e '.sessions | length == 1 and .[0].live' >/dev/null
jq -se 'map(.action) == ["session.list","session.get"]' "$API_LOG" >/dev/null
CMUX_MUNICATE_INLINE_MAX_BYTES=1 cmux-municate send oc-callee send "$long" >/dev/null
jq -se 'last | .payload.text | split("\n") | length == 3 and (.[1]|length)==51' "$API_LOG" >/dev/null
expect_exit 1 env WORKSPACE_LOG="$scratch/oc-failed-workspace" FAKE_CREATED=ses_bad123456 FAIL_CONTEXT=1 cmux-municate spawn --as opencode --no-say bad-callee
jq -e '.sessions["bad-callee"] == null and .meta["bad-callee"] == null' "$BUS/sessions.json" >/dev/null
OPENCODE_SESSION_ID=ses_self123456 CMUX_MUNICATE_STATE_DIR="$BUS" cmux-municate send user block self >/dev/null
jq -e '.meta.ses_self123456 // (.meta | to_entries[] | .value | select(.self == true)) | .harness == "opencode" and .route == "api"' "$BUS/sessions.json" >/dev/null
cmux-municate send ses_direct123456 send direct >/dev/null
cmux-municate send opencode:ses_delegated123456 send delegated >/dev/null
cmux-municate send surface:4 send pane >/dev/null
jq -e '[.sessions[]] | index("opencode:ses_direct123456") != null and index("opencode:ses_delegated123456") != null' "$BUS/sessions.json" >/dev/null
snapshot="$HOME/Library/Application Support/cmux/session-com.cmuxterm.app.json"
mkdir -p "${snapshot%/*}"
jq -nc --arg ws "$CMUX_WORKSPACE_ID" --arg pane "$DIRECT" --arg focused "$DIRECT" '
    {windows:[{tabManager:{workspaces:[{workspaceId:$ws,stableId:"eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee",
        focusedPanelId:$focused,panels:[{id:$pane,stableSurfaceId:"dddddddd-dddd-dddd-dddd-dddddddddddd"}]}]}}]}' > "$snapshot"
workspace_link=cmux://workspace/eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee
expect_exit 1 cmux-municate ask "$workspace_link" ambiguous
for candidate in "$CMUX_SURFACE_ID" "$CALLEE" "$DIRECT" caller callee fixture; do
    grep -Fq "$candidate" "$scratch/error" || fail "missing candidate $candidate"
done
cmux rpc system.tree | jq --arg d "$DIRECT" '.windows[0].workspaces[0].panes[0] |=
    (.ref="pane:1" | .surfaces |= map(select(.id == $d)))' > "$scratch/single-tree"
for address in "$DIRECT" cmux://surface/dddddddd-dddd-dddd-dddd-dddddddddddd "$workspace_link" workspace:1 pane:1; do
    CMUX_FIXTURE_TREE="$scratch/single-tree" cmux-municate send "$address" send 'same terminal' >/dev/null
done
jq -se '[.[] | select(.body == "same terminal") | .to] == [range(5) | "fixture"]' "$BUS/bus.jsonl" >/dev/null
jq -nc --arg d "$DIRECT" '{projections:[{surface_id:$d,stable_surface_id:"ffffffff-ffff-ffff-ffff-ffffffffffff"}]}' > "$scratch/catalog"
CMUX_FIXTURE_CATALOG="$scratch/catalog" cmux-municate send "cmux://surface/$CHILD_WORKSPACE?stable_surface_id=ffffffff-ffff-ffff-ffff-ffffffffffff" catalog >/dev/null
echo 'ok - direct addressing, catalog, snapshot and workspace ambiguity'
jq '.sessions += {probe1:"opencode:ses_probe123451",probe2:"opencode:ses_probe123452",probe3:"opencode:ses_probe123453"}' "$BUS/sessions.json" > "$scratch/registry"
mv "$scratch/registry" "$BUS/sessions.json"
: > "$API_LOG"
TRACK_PROBES=1 cmux-municate roster --probe --json | jq -e 'all(.sessions[]; .live == true)' >/dev/null
jq -se 'reduce .[].action as $a ({active:0,peak:0,count:0};
    if $a == "session.get" then .active += 1 | .count += 1 | .peak = ([.peak,.active] | max)
    elif $a == "probe.finished" then .active -= 1 else . end) | .count == 7 and .peak == 7 and .active == 0' "$API_LOG" >/dev/null
echo 'ok - OpenCode Plan lock, three API calls, rollback, self-registration, addressing, and route A/B frames'

cmux-municate dismiss --keep-pane fixture >/dev/null
cmux-municate spawn --as agy --task 'agy direct prompt' agy-callee 2> "$scratch/agy-warning"
grep -q "agy model 'missing' unavailable" "$scratch/agy-warning"
grep -q 'cmux-municate deliver.*--initial-prompt.*-i' "$WORKSPACE_LOG"
[ "$(awk 'previous == "--cwd" { print; exit } { previous=$0 }' "$WORKSPACE_LOG")" = "$PWD" ] || fail 'agy did not retain caller directory'
agy_id="$(jq -r 'select(.to=="agy-callee") | .id' "$BUS/bus.jsonl")"
CMUX_MUNICATE_STATE_DIR="$BUS" cmux-municate deliver --initial-prompt "$agy_id" | grep -q 'agy direct prompt'
export INITIAL_PROMPT_LOG="$scratch/initial-prompt"
launch="$(awk 'previous == "--command" { print; exit } { previous=$0 }' "$WORKSPACE_LOG")"
[[ "$launch" == *"$agy_id"* ]]
CMUX_MUNICATE_STATE_DIR="$BUS" bash -c "$launch"
grep -q 'agy direct prompt' "$INITIAL_PROMPT_LOG"
if jq -se --arg id "$agy_id" 'any(.[]; .text | contains($id))' "$PASTE_LOG" >/dev/null; then fail 'duplicated direct task via paste'; fi
CMUX_SURFACE_ID="$CALLEE_2" cmux-municate --channel hook-fixture deliver --agy-hook SessionStart <<<'{"conversationId":"fixture"}' | grep -qx '{}'
pending="$XDG_STATE_HOME/cmux-municate/pending/$CMUX_WORKSPACE_ID"
jq -e '.state == "idle"' "$pending/$CALLEE_2.state" >/dev/null
CMUX_SURFACE_ID="$CALLEE_2" cmux-municate --channel hook-fixture deliver --agy-hook Notification <<<'{"conversationId":"fixture"}' >/dev/null
CMUX_SURFACE_ID="$CALLEE_2" cmux-municate --channel hook-fixture deliver --agy-hook PreInvocation <<<'{"conversationId":"fixture"}' >/dev/null
jq -e '.state == "blocked"' "$pending/$CALLEE_2.state" >/dev/null
CMUX_SURFACE_ID="$CALLEE_2" cmux-municate --channel hook-fixture deliver --agy-hook Stop <<<'{"fullyIdle":true}' >/dev/null
jq -e '.state == "idle"' "$pending/$CALLEE_2.state" >/dev/null
CMUX_SURFACE_ID="$CALLEE_2" cmux-municate --channel hook-fixture deliver --agy-hook SessionEnd <<<'{}' >/dev/null
cmux-municate deliver --drain-agy "$CMUX_WORKSPACE_ID" "$CALLEE_2" ended
[ ! -f "$pending/$CALLEE_2.state" ]
echo 'ok - agy model fallback, direct prompt, Hook and drain'

# An agy dialog blocks paste, even for a manually registered session. A
# declared generic driver takes precedence over a leftover agy state file.
child_pending="$XDG_STATE_HOME/cmux-municate/pending/$CHILD_WORKSPACE"
expect_exit 1 env AGY_DIALOG=1 cmux-municate send agy-callee send 'protected metadata route'
CMUX_WORKSPACE_ID="$CMUX_WORKSPACE_ID" CMUX_SURFACE_ID="$CALLEE" cmux-municate --channel hook-fixture deliver --agy-hook SessionStart <<<'{"conversationId":"manual"}' >/dev/null
expect_exit 1 env AGY_DIALOG=1 cmux-municate send callee send 'protected inferred route'
CMUX_SURFACE_ID="$CALLEE" cmux-municate init --as custom callee >/dev/null
AGY_DIALOG=1 cmux-municate send callee send 'generic metadata overrides state' >/dev/null

queue_fixture() {
    local id="$1" label="$2"
    local event
    event="$(jq -Rce --arg id "$id" 'fromjson? | select(.id == $id)' "$BUS/bus.jsonl")"
    jq -nc --arg bus "$BUS" --arg text "$label" --argjson event "$event" \
        '{bus:$bus,text:$text,event:$event,queued_at:now}' > "$child_pending/$CALLEE_2.$id.json"
}
mkdir -p "$child_pending"
open_id="$(cmux-municate ask agy-callee 'queued open ask')"
closed_id="$(cmux-municate ask agy-callee 'queued closed ask')"
CMUX_WORKSPACE_ID="$CHILD_WORKSPACE" CMUX_SURFACE_ID="$CALLEE_2" CMUX_MUNICATE_STATE_DIR="$BUS" cmux-municate answer "$closed_id" closed >/dev/null
parallel_one="$(cmux-municate ask agy-callee --ref "$agy_id" 'first parallel ask')"
parallel_two="$(cmux-municate ask agy-callee --ref "$agy_id" 'second parallel ask')"
CMUX_SURFACE_ID="$CALLEE_2" cmux-municate answer "$parallel_one" closed >/dev/null
CMUX_SURFACE_ID="$CALLEE_2" cmux-municate inbox --json | jq -e --arg one "$parallel_one" --arg two "$parallel_two" '
    map(.last.id) | index($one) == null and index($two) != null' >/dev/null
legacy_root="$(cmux-municate send agy-callee 'legacy root')"
legacy_ask="$(cmux-municate ask agy-callee --ref "$legacy_root" 'legacy closed ask')"
append_old_answer abcdef01 "$legacy_root" "$legacy_ask"
legacy_next="$(cmux-municate ask agy-callee --ref "$legacy_root" 'ask after legacy answer')"
CMUX_SURFACE_ID="$CALLEE_2" cmux-municate inbox --json | jq -e --arg old "$legacy_ask" --arg next "$legacy_next" '
    map(.last.id) | index($old) == null and index($next) != null' >/dev/null
cp "$BUS/bus.jsonl" "$scratch/before-legacy-retry"
[ "$(CMUX_SURFACE_ID="$CALLEE_2" cmux-municate answer abcdef01 'legacy reply')" = abcdef01 ]
[ "$(CMUX_SURFACE_ID="$CALLEE_2" cmux-municate answer --redeliver abcdef01)" = abcdef01 ]
cmp "$scratch/before-legacy-retry" "$BUS/bus.jsonl"
queue_fixture "$open_id" replay-open-ask
queue_fixture "$closed_id" drop-closed-ask
queue_fixture "$agy_id" replay-done-send
queue_fixture "$parallel_one" drop-closed-parallel
queue_fixture "$parallel_two" replay-open-parallel
queue_fixture "$legacy_ask" drop-closed-legacy
queue_fixture "$legacy_next" replay-open-after-legacy
cmux-municate deliver --drain-agy "$CHILD_WORKSPACE" "$CALLEE_2" idle
jq -se 'any(.[]; .text == "replay-open-ask") and any(.[]; .text == "replay-done-send") and all(.[]; .text != "drop-closed-ask")' "$PASTE_LOG" >/dev/null
jq -se 'map(.text) | index("replay-open-parallel") != null and index("replay-open-after-legacy") != null and
    index("drop-closed-parallel") == null and index("drop-closed-legacy") == null' "$PASTE_LOG" >/dev/null
echo 'ok - four-level delivery routing and agy drain of pending sends and open asks'

cmux-municate dismiss --delete-session oc-callee >/dev/null
jq -se 'last | .action == "session.remove" and .sid == "ses_callee123456"' "$API_LOG" >/dev/null
expect_exit 1 env CLOSE_LAST_SURFACE=1 FAIL_CLOSE_WORKSPACE=1 cmux-municate dismiss agy-callee
grep -q 'confirmation_required' "$scratch/error"
jq -e '.sessions["agy-callee"] != null' "$BUS/sessions.json" >/dev/null
CLOSE_LAST_SURFACE=1 cmux-municate dismiss agy-callee | grep -q "closed workspace $CHILD_WORKSPACE"
grep -qxF "$CHILD_WORKSPACE" "$WORKSPACE_LOG"
grep -qxF -- '--force' "$WORKSPACE_LOG"
jq -e '.sessions["agy-callee"] == null' "$BUS/sessions.json" >/dev/null
hop_id="$(cmux-municate send callee send 'hop root')"
hop_next="$(CMUX_MUNICATE_MAX_HOPS=1 cmux-municate send callee send --ref "$hop_id" 'first hop')"
expect_exit 1 env CMUX_MUNICATE_MAX_HOPS=1 cmux-municate send callee send --ref "$hop_next" 'exceeds max hops'
echo 'ok - API/workspace dismissal and max hops'

main_name="$(jq -er '.sessions | to_entries[] | select(.value == "opencode:ses_self123456") | .key' "$BUS/sessions.json")"
OPENCODE_SESSION_ID=ses_self123456 WORKSPACE_LOG="$scratch/batch-workspace" FAKE_CREATED=ses_batch123456 \
    cmux-municate spawn --as opencode --no-say batch-callee >/dev/null
# Give the main session caller metadata so the self guard is what protects it.
jq -e --arg main "$main_name" '
    select(.meta[$main].self == true and .meta["batch-callee"].caller == $main) |
    .meta[$main].caller = "caller"' "$BUS/sessions.json" > "$scratch/registry"
mv "$scratch/registry" "$BUS/sessions.json"
cmux-municate dismiss --all-spawned >/dev/null
jq -e --arg main "$main_name" '
    .sessions[$main] == "opencode:ses_self123456" and .meta[$main].self == true and
    (.sessions | has("batch-callee")) and (.meta | has("batch-callee"))' "$BUS/sessions.json" >/dev/null
echo 'ok - default bulk dismissal preserves other callers and self registrations'
OPENCODE_SESSION_ID=ses_self123456 cmux-municate dismiss --all-spawned >/dev/null
jq -e '.sessions["batch-callee"] == null' "$BUS/sessions.json" >/dev/null

# Channel propagation, including the default override of a sticky OpenCode tab.
named="$XDG_STATE_HOME/cmux-municate/channels/isolated"
OPENCODE_SESSION_ID=ses_peer123456 cmux-municate --channel isolated init --opencode peer >/dev/null
cmux-municate ask --channel isolated peer 'named' >/dev/null
jq -se 'last.payload.text | contains(" channel=isolated]")' "$API_LOG" >/dev/null
OPENCODE_SESSION_ID=ses_peer123456 FAKE_CONTEXT="$named" cmux-municate roster --json |
    jq -e --arg named "$named" '.bus_dir == $named and .me == "peer"' >/dev/null
CMUX_MUNICATE_STATE_DIR="$scratch/explicit" OPENCODE_SESSION_ID=ses_peer123456 FAKE_CONTEXT="$named" \
    cmux-municate --channel default roster --json | jq -e --arg bus "$BUS" '.bus_dir == $bus' >/dev/null
FAKE_CONTEXT="$named" cmux-municate send ses_peer123456 send default >/dev/null
jq -se 'last.payload.text | contains(" channel=default]")' "$API_LOG" >/dev/null
cmux-municate --state-dir "$scratch/explicit" send ses_peer123456 send explicit >/dev/null
jq -se 'last.payload.text | contains(" state-dir=")' "$API_LOG" >/dev/null
named_id="$(cmux-municate --channel isolated send user send first)"
cmux-municate --channel isolated deliver --initial-prompt "$named_id" | grep -F ' channel=isolated]' >/dev/null
cmux-municate --channel isolated send all ask 'named broadcast' >/dev/null
jq '.sessions += {mine:"opencode:ses_mychild", other:"opencode:ses_otherchild", gone:"opencode:ses_deadchild"} |
    .meta += {mine:{caller:"caller"},other:{caller:"callee"},gone:{caller:"caller"}}' \
    "$BUS/sessions.json" > "$scratch/prepared"
mv "$scratch/prepared" "$BUS/sessions.json"
cmux-municate send all ask 'default broadcast' >/dev/null 2> "$scratch/broadcast"
grep -q 'skipping unreachable recipient.*gone' "$scratch/broadcast"
jq -se '[.[] | select(.body == "default broadcast") | .to] == ["mine"]' "$BUS/bus.jsonl" >/dev/null
echo 'ok - named and explicit doorbells, sticky context and default override'

# Occupied keys are never probed, including with 32-character requested names.
long_name=abcdefghijklmnopqrstuvwxyz123456
OPENCODE_SESSION_ID=ses_deadoriginal cmux-municate init --opencode "$long_name" >/dev/null
: > "$API_LOG"
collision_receipt="$(FAKE_CREATED=ses_collision WORKSPACE_LOG="$scratch/collision-tui" \
    cmux-municate spawn --as opencode --task collision "$long_name")"
collision_name="$(awk '{print $3}' <<< "$collision_receipt")"
[[ "$collision_name" =~ ^abcdefghijklmnopqrstuvwxyz1-[a-f0-9]{4}$ ]] || fail "unexpected collision receipt: $collision_receipt"
jq -se --arg name "$collision_name" '
    map(.action) == ["session.create","experimental.session.instructions.entry.put","session.prompt"] and
    .[0].payload.metadata["cmux-municate"].name == $name and .[1].payload.value.name == $name
' "$API_LOG" >/dev/null
jq -se --arg name "$collision_name" 'last.to == $name and last.body == "collision"' "$BUS/bus.jsonl" >/dev/null
init_collision="$(CMUX_SURFACE_ID="$DIRECT" cmux-municate init caller | awk '{print $3}')"
[[ "$init_collision" =~ ^caller-[a-f0-9]{4}$ ]]
[ "$(CMUX_SURFACE_ID="$DIRECT" cmux-municate init "$init_collision" | awk '{print $3}')" = "$init_collision" ]
api_alias="$(OPENCODE_SESSION_ID=ses_init_alias cmux-municate init --opencode caller | awk '{print $3}')"
[[ "$api_alias" =~ ^caller-[a-f0-9]{4}$ ]]
OPENCODE_SESSION_ID=ses_init_alias cmux-municate init --opencode renamed-api >/dev/null
OPENCODE_SESSION_ID=ses_init_alias cmux-municate roster --json | jq -e '.me == "renamed-api"' >/dev/null
update_config() {
    jq "$1" "$CMUX_MUNICATE_CONFIG_FILE" > "$scratch/updated-config"
    mv "$scratch/updated-config" "$CMUX_MUNICATE_CONFIG_FILE"
}
update_config '.roles.plan.harnesses.opencode.toolbar_preset = "configured-but-unavailable"'
printf '%s\n' '{"plugins":[]}' > "$OPENCODE_CONFIG_DIR/cli.json"
FAKE_CREATED=ses_fallback WORKSPACE_LOG="$scratch/fallback-tui" cmux-municate spawn --role plan --no-say fallback >/dev/null
jq -se '[.[] | select(.action == "session.create")][-1].payload | has("model") == false and .metadata["cmux-municate"].profile == null' "$API_LOG" >/dev/null
echo 'ok - local collision suffix, consistent final name and optional toolbar fallback'

printf '%s\n' '{"plugins":[{"package":"fixture/prompt-toolbar","options":{"presets":[{"id":"exec","plan":{"providerID":"fixture","modelID":"toolbar-exec"}},{"id":"custom-preset","plan":{"providerID":"fixture","modelID":"toolbar-custom"}},{"id":"unknown-role","plan":{"providerID":"fixture","modelID":"toolbar-unknown"}}]}}]}' > "$OPENCODE_CONFIG_DIR/cli.json"
update_config '
    .roles.exec.harnesses.opencode.models = {plan:"fixture/role-plan#low",build:"fixture/role-build"} |
    .roles.exec.harnesses.opencode.model = "fixture/role-single" |
    .harness_info.opencode.default_models = {plan:"fixture/harness-plan",build:"fixture/harness-build"} |
    .harness_info.opencode.default_model = "fixture/harness-single" |
    .roles.plan.harnesses.opencode.model = "fixture/plan-single"
'
expect_api_model() {
    local name="$1" expected_model="$2" expected_preset="$3"
    shift 3
    FAKE_CREATED="ses_$name" WORKSPACE_LOG="$scratch/models-tui" \
        cmux-municate spawn --no-say "$@" "$name" 2> "$scratch/model-warning" >/dev/null
    jq -se --arg model "$expected_model" --arg profile "$expected_preset" '
        [.[] | select(.action == "session.create")][-1].payload |
        .agent == "plan" and (.metadata["session-spawn"] == null) and
        (.metadata["cmux-municate"].profile == (if $profile == "" then null else $profile end)) and
        (if $model == "" then has("model") == false else
            .model | (.providerID + "/" + .id + (if .variant then "#" + .variant else "" end)) == $model
        end)
    ' "$API_LOG" >/dev/null
    cmux-municate dismiss "$name" >/dev/null
}
expect_api_model l1-explicit fixture/explicit '' --profile Team.exec --role exec --model fixture/explicit
expect_api_model l1-default '' '' --role exec --model default
expect_api_model l1-dash '' '' --role exec --model=-
expect_api_model l2-implied fixture/toolbar-exec exec --role exec
expect_api_model l2-unknown fixture/toolbar-unknown unknown-role --role unknown-role
grep -q "warning: unknown role 'unknown-role'" "$scratch/model-warning"
expect_api_model l4-unknown fixture/harness-plan '' --role unconfigured
update_config '.roles["Team.exec"].harnesses.opencode.toolbar_preset = "custom-preset"'
expect_api_model l2-explicit fixture/toolbar-custom custom-preset --as opencode
update_config '.roles.exec.harnesses.opencode.toolbar_preset = null'
expect_api_model l3-plan fixture/role-plan#low '' --role exec
expect_api_model l3-single fixture/plan-single '' --role plan
update_config 'del(.roles.plan.harnesses.opencode.model, .harness_info.opencode.default_models)'
expect_api_model l4-single fixture/harness-single '' --role plan
update_config 'del(.harness_info.opencode.default_model)'
expect_api_model l5-cli '' '' --role plan
echo 'ok - five model levels, toolbar preset states, role fallback and Plan model precedence'

expect_exit 2 cmux-municate spawn --as opencode --role exec --mode build --no-say oc-cli-mode-blocked
update_config '.roles.research = {default_harness:"opencode",harnesses:{opencode:{mode:"research",model:"fixture/research-fast",toolbar_preset:null}}}'
FAKE_CREATED=ses_research1 WORKSPACE_LOG="$scratch/research-tui" \
    cmux-municate spawn --role research --no-say oc-research >/dev/null
jq -se '[.[] | select(.action == "session.create")][-1].payload |
    .agent == "research" and .title == "oc-research (research)" and
    .metadata["cmux-municate"].profile == null and
    (.model.providerID + "/" + .model.id) == "fixture/research-fast"' "$API_LOG" >/dev/null
jq -e '.meta["oc-research"].agent == "research"' "$BUS/sessions.json" >/dev/null
cmux-municate dismiss oc-research >/dev/null
update_config '.roles.research.harnesses.opencode = {mode:"build",models:{plan:"fixture/plan",build:"fixture/build"},toolbar_preset:null}'
FAKE_CREATED=ses_research2 WORKSPACE_LOG="$scratch/research-tui" \
    cmux-municate spawn --role research --no-say oc-research-build >/dev/null
jq -se '[.[] | select(.action == "session.create")][-1].payload |
    .agent == "build" and (.model.providerID + "/" + .model.id) == "fixture/build"' "$API_LOG" >/dev/null
cmux-municate dismiss oc-research-build >/dev/null
echo 'ok - OpenCode API blocks CLI --mode while honoring configured role mode and mode-matched models'

update_config '
    .roles.agy = {default_harness:"agy",harnesses:{agy:{model:"unavailable#high",mode:"plan"}}} |
    .harness_info.agy.default_model = "available" |
    .harness_info.agy.default_mode = "auto"
'
cmux-municate spawn --role agy --no-say agy-level4 2> "$scratch/agy-warning" >/dev/null
grep -q "agy model 'unavailable#high' unavailable" "$scratch/agy-warning"
grep -q -- '--model available --mode plan$' "$WORKSPACE_LOG"
! grep -q -- '--effort' "$WORKSPACE_LOG" || fail 'L3 effort carried into L4'
jq -e '.meta["agy-level4"] | .model == "available" and .model_fallback' "$BUS/sessions.json" >/dev/null
cmux-municate dismiss agy-level4 >/dev/null
update_config '.roles.agy.harnesses.agy |= (.model = "family#medium" | .mode = "default")'
cmux-municate spawn --role agy --no-say agy-family >/dev/null
grep -q -- '--model family-medium$' "$WORKSPACE_LOG"
! grep -Eq -- ' --(mode|effort) ' "$WORKSPACE_LOG" || fail 'sentinel mode or duplicate effort reached agy'
cmux-municate dismiss agy-family >/dev/null
cmux-municate spawn --role agy --mode auto --model 'available#high' --no-say agy-base >/dev/null
grep -q -- '--model available --effort high --mode auto$' "$WORKSPACE_LOG"
cmux-municate dismiss agy-base >/dev/null
expect_exit 2 cmux-municate spawn --role agy --model unavailable --no-say agy-explicit-invalid
echo 'ok - agy role-to-Harness fallback, catalog variants, and mode precedence'

update_config '
    .roles.grok = {default_harness:"grok",harnesses:{grok:{model:"missing",effort:"medium"}}} |
    .harness_info.grok.default_model = "grok-default"
'
cmux-municate spawn --role grok --mode plan --task 'grok direct prompt' grok-callee 2> "$scratch/grok-warning"
grep -q "grok model 'missing' unavailable" "$scratch/grok-warning"
launch="$(awk 'previous == "--command" { print; exit } { previous=$0 }' "$WORKSPACE_LOG")"
[[ "$launch" == *'--model grok-default --reasoning-effort medium --permission-mode plan'* ]]
bash -c "$launch"
grep -q 'grok direct prompt' "$INITIAL_PROMPT_LOG"
jq -e '.meta["grok-callee"] | .model == "grok-default" and .model_fallback' "$BUS/sessions.json" >/dev/null
cmux-municate dismiss grok-callee >/dev/null
expect_exit 2 cmux-municate spawn --role grok --model not-a-model --no-say grok-bad-model
GROK_CATALOG=fail cmux-municate spawn --role grok --model grok-fixture --no-say grok-explicit 2> "$scratch/grok-warning" >/dev/null
grep -q 'passing --model to grok without validation' "$scratch/grok-warning"
grep -q -- '--model grok-fixture --reasoning-effort medium' "$WORKSPACE_LOG"
cmux-municate dismiss grok-explicit >/dev/null
for catalog in fail empty banner; do
    GROK_CATALOG="$catalog" cmux-municate spawn --role grok --no-say grok-fallback 2> "$scratch/grok-warning" >/dev/null
    grep -q 'using CLI default' "$scratch/grok-warning"
    ! grep -q -- ' --model ' "$WORKSPACE_LOG" || fail 'unavailable Grok catalog kept an implicit model'
    grep -q -- '--reasoning-effort medium' "$WORKSPACE_LOG"
    cmux-municate dismiss grok-fallback >/dev/null
done
cmux-municate spawn --role grok --no-say grok-callee 2> "$scratch/grok-warning" >/dev/null
echo 'ok - Grok catalog parsing, explicit model handling, fallback and positional launch'

# Capture detached commands; run their drain entry point explicitly for deterministic assertions.
mkdir -p "$scratch/grok-async"
export GROK_DRAIN_LOG="$scratch/grok-drains"
cat > "$scratch/grok-async/nohup" <<'NOHUP'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GROK_DRAIN_LOG"
NOHUP
chmod +x "$scratch/grok-async/nohup"
grok_async() {
    PATH="$scratch/grok-async:$PATH" CMUX_MUNICATE_NO_ASYNC_NOTIFY=0 "$@"
}
grok_hook() {
    CMUX_WORKSPACE_ID="$CHILD_WORKSPACE" CMUX_SURFACE_ID="$CALLEE_2" \
        grok_async cmux-municate deliver --grok-hook "$1" <<< "$2" | grep -qx '{}'
}
grok_state="$child_pending/$CALLEE_2.grok.state"
export GROK_SCREEN=1
grok_queued() {
    local files=("$child_pending/$CALLEE_2."*.json)
    [ -f "${files[0]}" ]
}
grok_pending() { jq -e --arg state "$1" '.state == $state' "$grok_state" >/dev/null; }

: > "$PASTE_LOG"
rm -f "$GROK_DRAIN_LOG"
grok_async cmux-municate send grok-callee 'queued before hook startup' >/dev/null
[ ! -s "$PASTE_LOG" ]
grok_queued
grok_hook SessionStart '{}'
grok_pending idle
cmux-municate deliver --drain-grok "$CHILD_WORKSPACE" "$CALLEE_2" idle
grep -q 'queued before hook startup' "$PASTE_LOG"
! grok_queued || fail 'SessionStart backlog was not drained'

grok_hook PreToolUse '{}'
grok_pending busy
grok_hook UserPromptSubmit '{"promptId":"p1"}'
grok_hook UserPromptSubmit '{"promptId":"p2"}'
grok_hook Notification '{"notificationType":"permission_prompt"}'
grok_hook PreToolUse '{}'
grok_hook Stop '{"reason":"shutdown","promptId":"p2"}'
grok_hook StopCancelled '{"promptId":"p1"}'
grok_hook StopFailure '{"promptId":"p1"}'
grok_hook Stop '{"reason":"end_turn","promptId":"p1"}'
grok_hook Notification '{"notificationType":"task_complete"}'
cp "$grok_state" "$scratch/grok-before-child"
for hook in SessionStart UserPromptSubmit PreToolUse Notification Stop StopCancelled StopFailure SessionEnd; do
    grok_hook "$hook" '{"subagentType":"explore","reason":"end_turn","notificationType":"idle_prompt"}'
    cmp "$grok_state" "$scratch/grok-before-child"
done
jq -e '.state == "blocked" and .promptId == "p2"' "$grok_state" >/dev/null

# Manually registered panes have no Harness metadata; the Grok state selects the driver.
jq 'del(.meta["grok-callee"])' "$BUS/sessions.json" > "$scratch/grok-registry"
mv "$scratch/grok-registry" "$BUS/sessions.json"
: > "$PASTE_LOG"
grok_async cmux-municate send grok-callee 'queued while blocked' >/dev/null
[ ! -s "$PASTE_LOG" ]
grok_queued
grok_hook Notification '{"notificationType":"idle_prompt"}'
grok_pending idle
GROK_DRAFT=1 cmux-municate deliver --drain-grok "$CHILD_WORKSPACE" "$CALLEE_2" idle
[ ! -s "$PASTE_LOG" ]
grok_queued
GROK_SCREEN_DRAFT=1 cmux-municate deliver --drain-grok "$CHILD_WORKSPACE" "$CALLEE_2" idle
[ ! -s "$PASTE_LOG" ]
grok_queued
GROK_SCREEN_BUSY=1 cmux-municate deliver --drain-grok "$CHILD_WORKSPACE" "$CALLEE_2" idle
[ ! -s "$PASTE_LOG" ]
grok_queued
cmux-municate deliver --drain-grok "$CHILD_WORKSPACE" "$CALLEE_2" idle
grep -q 'queued while blocked' "$PASTE_LOG"
! grep -q 'paste.*--force' "$CMUX_LOG" || fail 'Grok delivery used forced paste'
for hook in Stop StopCancelled StopFailure; do
    grok_hook UserPromptSubmit '{"promptId":"current"}'
    grok_hook "$hook" '{"promptId":"current","reason":"end_turn"}'
    grok_pending idle
done
grok_hook UserPromptSubmit '{}'
grok_async cmux-municate send grok-callee 'queued before exit' >/dev/null
grok_hook SessionEnd '{}'
grok_pending ended
cmux-municate deliver --drain-grok "$CHILD_WORKSPACE" "$CALLEE_2" ended
[ ! -e "$grok_state" ]
! grok_queued || fail 'SessionEnd left queued delivery'
grep -q -- "--drain-grok $CHILD_WORKSPACE $CALLEE_2 retry" "$GROK_DRAIN_LOG"
[ "$(grep -c -- "--drain-grok $CHILD_WORKSPACE $CALLEE_2 idle" "$GROK_DRAIN_LOG")" = 5 ]
grep -q -- "--drain-grok $CHILD_WORKSPACE $CALLEE_2 ended" "$GROK_DRAIN_LOG"
cmux-municate dismiss grok-callee >/dev/null

update_config '.roles.grok.harnesses.grok.context_window = "500k" | .harness_info.grok.default_context_window = 256000'
grok_async cmux-municate spawn --role grok --task 'start before context switch' grok-context >/dev/null
jq -e --arg surface "$CALLEE_2" '.sessions["grok-context"] == $surface' "$BUS/sessions.json" >/dev/null
jq -se 'any(.[]; .to == "grok-context" and .body == "start before context switch")' "$BUS/bus.jsonl" >/dev/null
jq -e '.text == "/context-window 500k" and .event == null' "$child_pending/$CALLEE_2."*.json >/dev/null
grok_hook SessionStart '{}'
GROK_SCREEN_PLACEHOLDER=1 cmux-municate deliver --drain-grok "$CHILD_WORKSPACE" "$CALLEE_2" idle
jq -se 'any(.[]; .text == "/context-window 500k")' "$PASTE_LOG" >/dev/null
grok_hook SessionEnd '{}'
cmux-municate deliver --drain-grok "$CHILD_WORKSPACE" "$CALLEE_2" ended
cmux-municate dismiss grok-context >/dev/null
update_config 'del(.roles.grok.harnesses.grok.context_window)'
grok_async cmux-municate spawn --role grok --no-say grok-context >/dev/null
jq -e '.text == "/context-window 256000"' "$child_pending/$CALLEE_2."*.json >/dev/null
grok_hook SessionEnd '{}'
cmux-municate deliver --drain-grok "$CHILD_WORKSPACE" "$CALLEE_2" ended
cmux-municate dismiss grok-context >/dev/null
update_config '.roles.grok.harnesses.grok.context_window = "500k\n"'
expect_exit 2 cmux-municate spawn --role grok --no-say grok-context-invalid
grep -q 'context_window contains control characters' "$scratch/error"
echo 'ok - Grok context-window queues after registration, fallback, control validation and placeholder'
unset GROK_SCREEN
echo 'ok - Grok eight Hook transitions, stale/child events, pending retry and cleanup'

(
    identity_bus="$scratch/identity bus"
    export CMUX_MUNICATE_STATE_DIR="$identity_bus"
    export CMUX_FIXTURE_TREE="$scratch/identity-tree" PASTE_LOG="$scratch/identity-paste"
    old=55555555-5555-5555-5555-555555555555
    moved=66666666-6666-6666-6666-666666666666
    other=77777777-7777-7777-7777-777777777777
    replacement=88888888-8888-8888-8888-888888888888
    tree() {
        jq -n --arg a "$CMUX_SURFACE_ID" --arg old "$1" --arg moved "$moved" --arg other "$other" \
            --arg new "$replacement" --arg ws "$CMUX_WORKSPACE_ID" --arg child "$CHILD_WORKSPACE" '
            def workspace($id; $ids): {id:$id,panes:[{surfaces:[$ids[] | select(length > 0) | {id:.,type:"terminal"}]}]};
            {windows:[{workspaces:[workspace($ws; [$a,$old,$new])]}, {workspaces:[workspace($child; [$moved,$other])]}]}' > "$CMUX_FIXTURE_TREE"
    }
    in_pane() { local workspace="$1" surface="$2"; shift 2; CMUX_WORKSPACE_ID="$workspace" CMUX_SURFACE_ID="$surface" "$@"; }
    identity_hook() {
        local workspace="$1" surface="$2" driver="$3" hook="$4" payload="$5"
        in_pane "$workspace" "$surface" cmux-municate deliver "--$driver-hook" "$hook" <<< "$payload" | grep -qx '{}'
    }
    check_binding() {
        jq -e --arg n "$1" --arg a "$2" --arg sid "$3" '.sessions[$n] == $a and .meta[$n].session_id == $sid' "$identity_bus/sessions.json" >/dev/null
    }
    check_paste() {
        jq -se --arg id "$1" --arg a "$2" '[.[] | select(.text | split("\n")[0] | contains(" · " + $id + " ")) | .address] == [$a]' "$PASTE_LOG" >/dev/null
    }
    blocked_send() {
        cp "$identity_bus/bus.jsonl" "$scratch/identity-before-events"
        cp "$PASTE_LOG" "$scratch/identity-before-paste"
        expect_exit 1 "$@"
        cmp "$identity_bus/bus.jsonl" "$scratch/identity-before-events"
        cmp "$PASTE_LOG" "$scratch/identity-before-paste"
    }
    tree "$old"
    cmux-municate init sender >/dev/null
    in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate init --as agy agy-bound >/dev/null
    identity_hook "$CMUX_WORKSPACE_ID" "$old" agy SessionStart '{"conversationId":"agy-original"}'
    check_binding agy-bound "$old" agy-original
    jq -e '.session_id == "agy-original"' "$pending/$old.state" >/dev/null
    in_pane "$CHILD_WORKSPACE" "$moved" cmux-municate init --as agy borrowed >/dev/null
    identity_hook "$CHILD_WORKSPACE" "$moved" agy SessionStart '{"conversation":"other-registered"}'
    check_binding borrowed "$moved" other-registered
    initial_delivery="$(cmux-municate send agy-bound 'before moving')"
    check_paste "$initial_delivery" "$old"
    identity_hook "$CMUX_WORKSPACE_ID" "$old" agy SessionStart '{"conversationId":"switched"}'
    check_binding agy-bound "$old" agy-original
    identity_hook "$CHILD_WORKSPACE" "$other" grok SessionStart '{"sessionId":"agy-original"}'
    blocked_send cmux-municate send agy-bound 'zero matches after switch'
    grep -q '0 matching live panes' "$scratch/error"
    blocked_send env CMUX_SURFACE_ID="$old" cmux-municate send sender 'cannot impersonate'
    grep -q 'source session identity' "$scratch/error"
    identity_hook "$CHILD_WORKSPACE" "$other" agy SessionStart '{"conversationId":"agy-original"}'
    identity_hook "$CHILD_WORKSPACE" "$moved" agy SessionStart '{"conversationId":"agy-original"}'
    blocked_send cmux-municate ask agy-bound 'ambiguous live panes'
    grep -q '2 matching live panes' "$scratch/error"
    identity_hook "$CHILD_WORKSPACE" "$other" agy SessionEnd '{}'
    jq -e '.state == "ended"' "$child_pending/$other.state" >/dev/null
    tree ""
    agy_ask="$(cmux-municate ask agy-bound 'after unique rebind')"
    check_binding agy-bound "$moved" agy-original
    check_binding borrowed "$moved" other-registered
    check_paste "$agy_ask" "$moved"
    agy_reply="$(in_pane "$CHILD_WORKSPACE" "$moved" cmux-municate answer "$agy_ask" 'verified source')"
    jq -se --arg id "$agy_reply" 'last | .id == $id and .from == "agy-bound"' "$identity_bus/bus.jsonl" >/dev/null
    jq '.sessions.duplicate = .sessions["agy-bound"] | .meta.duplicate = .meta["agy-bound"]' "$identity_bus/sessions.json" > "$scratch/identity-registry"
    mv "$scratch/identity-registry" "$identity_bus/sessions.json"
    blocked_send env CMUX_WORKSPACE_ID="$CHILD_WORKSPACE" CMUX_SURFACE_ID="$moved" cmux-municate send sender 'ambiguous source'
    grep -q 'source pane matches multiple registered sessions' "$scratch/error"
    jq 'del(.sessions.duplicate,.meta.duplicate)' "$identity_bus/sessions.json" > "$scratch/identity-registry"
    mv "$scratch/identity-registry" "$identity_bus/sessions.json"
    identity_hook "$CHILD_WORKSPACE" "$moved" agy SessionEnd '{}'
    blocked_send cmux-municate ask agy-bound 'cannot deliver to ended'
    blocked_send cmux-municate ask all 'bound broadcasts must block'
    grep -q '0 matching live panes' "$scratch/error" || fail 'bound broadcast did not reach identity validation'

    # An explicit registry can bind from a Hook that ran before registration.
    in_pane "$CMUX_WORKSPACE_ID" "$replacement" cmux-municate init grok-first >/dev/null
    identity_hook "$CMUX_WORKSPACE_ID" "$replacement" grok SessionStart '{"sessionId":"first-hook"}'
    check_binding grok-first "$replacement" first-hook
    identity_hook "$CMUX_WORKSPACE_ID" "$replacement" grok SessionStart '{"session_id":"different-hook"}'
    check_binding grok-first "$replacement" first-hook
    cmux-municate dismiss --keep-pane grok-first >/dev/null
    CMUX_MUNICATE_STATE_DIR="$scratch/hook-other-bus" identity_hook "$CHILD_WORKSPACE" "$other" grok SessionStart '{"session_id":"grok-original"}'
    in_pane "$CHILD_WORKSPACE" "$other" cmux-municate init --as grok grok-bound >/dev/null
    check_binding grok-bound "$other" grok-original
    jq -e '.session_id == "grok-original"' "$child_pending/$other.grok.state" >/dev/null
    export GROK_SCREEN=1
    grok_ask_id="$(in_pane "$CHILD_WORKSPACE" "$other" cmux-municate ask sender 'answer after moving')"
    identity_hook "$CHILD_WORKSPACE" "$other" grok SessionStart '{"sessionId":"unrelated"}'
    expect_exit 1 cmux-municate answer "$grok_ask_id" 'saved before rebind'
    grep -q 'was saved but not delivered' "$scratch/error"
    saved_id="$(jq -sr 'last.id' "$identity_bus/bus.jsonl")"
    cp "$identity_bus/bus.jsonl" "$scratch/identity-before-redelivery"
    identity_hook "$CMUX_WORKSPACE_ID" "$replacement" grok SessionStart '{"sessionId":"grok-original"}'
    [ "$(cmux-municate answer --redeliver "$grok_ask_id")" = "$saved_id" ]
    check_binding grok-bound "$replacement" grok-original
    check_paste "$saved_id" "$replacement"
    cmp "$identity_bus/bus.jsonl" "$scratch/identity-before-redelivery"

    # A mock nohup lets the test exercise queue enqueue/drain without a real worker.
    queued_id="$(GROK_DRAFT=1 grok_async cmux-municate send grok-bound 'queued for original')"
    identity_hook "$CMUX_WORKSPACE_ID" "$replacement" grok SessionStart '{"sessionId":"queue-intruder"}'
    cp "$PASTE_LOG" "$scratch/identity-before-drain"
    cmux-municate deliver --drain-grok "$CMUX_WORKSPACE_ID" "$replacement" idle
    cmp "$PASTE_LOG" "$scratch/identity-before-drain"
    jq -e --arg id "$queued_id" '.event.id == $id and .session_id == "grok-original"' "$pending/$replacement."*.json >/dev/null
    check_binding grok-bound "$replacement" grok-original
    identity_hook "$CMUX_WORKSPACE_ID" "$replacement" grok SessionStart '{"sessionId":"grok-original"}'
    cmux-municate deliver --drain-grok "$CMUX_WORKSPACE_ID" "$replacement" idle
    check_paste "$queued_id" "$replacement"
    unset GROK_SCREEN

    # Preserve a blocked cold entry, then restore it to a different workspace.
    jq '{"agy-bound":{address:.sessions["agy-bound"],meta:.meta["agy-bound"]}}' "$identity_bus/sessions.json" > "$identity_bus/archived.json"
    jq 'del(.sessions["agy-bound"],.meta["agy-bound"])' "$identity_bus/sessions.json" > "$scratch/identity-registry"
    mv "$scratch/identity-registry" "$identity_bus/sessions.json"
    blocked_send cmux-municate send agy-bound 'cold target unavailable'
    jq -e 'has("agy-bound")' "$identity_bus/archived.json" >/dev/null
    tree "$old"
    identity_hook "$CMUX_WORKSPACE_ID" "$old" agy SessionStart '{"conversationId":"agy-original"}'
    cold_id="$(cmux-municate send agy-bound 'cold target restored')"
    check_binding agy-bound "$old" agy-original
    check_paste "$cold_id" "$old"
    jq -e 'has("agy-bound") | not' "$identity_bus/archived.json" >/dev/null

    # Generic registration does not bind an unrelated Hook's state.
    in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate init --as claude recovery >/dev/null
    live_name="$(in_pane "$CHILD_WORKSPACE" "$other" cmux-municate init --as claude recovery | awk '{print $3}')"
    [[ "$live_name" =~ ^recovery-[a-f0-9]{4}$ ]]
    printf '%s\n' '{"windows":[{}]}' > "$CMUX_FIXTURE_TREE"
    unknown_name="$(in_pane "$CHILD_WORKSPACE" "$moved" cmux-municate init --as claude recovery | awk '{print $3}')"
    [[ "$unknown_name" =~ ^recovery-[a-f0-9]{4}$ ]]
    tree ""
    [ "$(in_pane "$CHILD_WORKSPACE" "$other" cmux-municate init --as claude recovery | awk '{print $3}')" = recovery ]
    jq -e --arg a "$other" '.sessions.recovery == $a and (.meta.recovery | has("session_id") | not)' "$identity_bus/sessions.json" >/dev/null

    tree "$old"
    jq '.meta["agy-bound"] += {caller:"sender",model:"fixture",spawned_at:"original"}' "$identity_bus/sessions.json" > "$scratch/identity-registry"
    mv "$scratch/identity-registry" "$identity_bus/sessions.json"
    identity_hook "$CMUX_WORKSPACE_ID" "$old" agy SessionStart '{"conversationId":"agy-new"}'
    cp "$identity_bus/sessions.json" "$scratch/rebind-before"
    expect_exit 1 in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate init agy-bound
    grep -Fq 'init --rebind agy-bound' "$scratch/error"
    cmp "$scratch/rebind-before" "$identity_bus/sessions.json"
    blocked_send in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate send sender 'before explicit rebind'
    grep -Fq 'source session identity does not match its registration (agy-bound)' "$scratch/error"
    grep -Fq 'init --rebind agy-bound' "$scratch/error"

    identity_hook "$CHILD_WORKSPACE" "$moved" agy SessionStart '{"conversationId":"agy-original"}'
    expect_exit 1 in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate init --rebind agy-bound
    grep -Fq 'still active in another pane' "$scratch/error"
    identity_hook "$CMUX_WORKSPACE_ID" "$old" agy SessionStart '{"conversationId":"agy-original"}'
    expect_exit 1 in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate init --rebind agy-bound
    grep -Fq 'still active in another pane' "$scratch/error"
    printf '%s\n' '{"windows":[{}]}' > "$CMUX_FIXTURE_TREE"
    expect_exit 1 env OPENCODE_SESSION_ID=ses_rebind cmux-municate init --opencode --rebind agy-bound
    grep -Fq 'cannot obtain live cmux terminal inventory' "$scratch/error"
    tree "$old"
    expect_exit 1 in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate init --rebind missing
    grep -Fq 'cannot rebind unknown session' "$scratch/error"
    expect_exit 1 in_pane "$CMUX_WORKSPACE_ID" "$replacement" cmux-municate init --as agy --rebind agy-bound
    grep -Fq 'current Hook session ID unavailable' "$scratch/error"
    cmp "$scratch/rebind-before" "$identity_bus/sessions.json"

    identity_hook "$CHILD_WORKSPACE" "$moved" agy SessionEnd '{}'
    identity_hook "$CMUX_WORKSPACE_ID" "$old" agy SessionStart '{"conversationId":"agy-new"}'
    in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate init --rebind agy-bound >/dev/null
    check_binding agy-bound "$old" agy-new
    jq -e '.meta["agy-bound"] | .caller == "sender" and .harness == "agy" and .model == "fixture"' "$identity_bus/sessions.json" >/dev/null
    delivered="$(cmux-municate send agy-bound 'after explicit rebind')"
    check_paste "$delivered" "$old"
    in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate send sender 'outbound after rebind' >/dev/null
    in_pane "$CMUX_WORKSPACE_ID" "$old" env FAKE_CREATED=ses_rebind_child cmux-municate spawn --as opencode --no-say rebind-child >/dev/null
    jq -e '.meta["rebind-child"].caller == "agy-bound"' "$identity_bus/sessions.json" >/dev/null

    identity_hook "$CMUX_WORKSPACE_ID" "$old" agy SessionEnd '{}'
    OPENCODE_SESSION_ID=ses_rebind_old cmux-municate init --opencode --rebind agy-bound >/dev/null
    jq -e '.meta["agy-bound"] | .route == "api" and .harness == "opencode" and .opencode_session_id == "ses_rebind_old" and
        .caller == "sender" and .spawned_at == "original" and (has("session_id") or has("session_driver") | not)' "$identity_bus/sessions.json" >/dev/null
    OPENCODE_SESSION_ID=ses_rebind_new cmux-municate init --opencode fork-alias >/dev/null
    jq '.sessions["second-alias"] = .sessions["fork-alias"]' "$identity_bus/sessions.json" > "$scratch/identity-registry"
    mv "$scratch/identity-registry" "$identity_bus/sessions.json"
    cp "$identity_bus/sessions.json" "$scratch/rebind-before"
    expect_exit 1 env OPENCODE_SESSION_ID=ses_rebind_new FAIL_CONTEXT=1 cmux-municate init --opencode --rebind agy-bound
    grep -Fq 'failed to write context' "$scratch/error"
    jq -S . "$scratch/rebind-before" > "$scratch/rebind-expected"
    jq -S . "$identity_bus/sessions.json" > "$scratch/rebind-actual"
    cmp "$scratch/rebind-expected" "$scratch/rebind-actual"
    OPENCODE_SESSION_ID=ses_rebind_new cmux-municate init --opencode --rebind agy-bound >/dev/null
    jq -e '.sessions["agy-bound"] == "opencode:ses_rebind_new" and (.sessions | has("fork-alias") or has("second-alias") | not) and
        (.meta["agy-bound"] | .caller == "sender" and .model == "fixture")' "$identity_bus/sessions.json" >/dev/null
    identity_hook "$CMUX_WORKSPACE_ID" "$old" agy SessionStart '{"conversationId":"agy-rebound"}'
    in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate init --rebind agy-bound >/dev/null
    check_binding agy-bound "$old" agy-rebound
    jq -e '.meta["agy-bound"] | .route == "cmux" and .caller == "sender" and .spawned_at == "original" and
        (has("opencode_session_id") or has("agent") or has("harness") | not)' "$identity_bus/sessions.json" >/dev/null
    echo 'ok - T1–T5 explicit rebind, source hints, cross-route guard and API alias rollback'

    export AGY_BRAIN_DIR="$scratch/agy-brain"
    transcript() {
        local path="$AGY_BRAIN_DIR/$1/.system_generated/logs"
        shift
        mkdir -p "$path"
        printf '%s\n' "$@" > "$path/transcript.jsonl"
    }
    user_input() { jq -nc --arg content "$1" '{type:"USER_INPUT",content:$content}'; }
    event_header() {
        jq -r --arg id "$1" 'select(.text | contains(" · " + $id + " ")) | .text | split("\n")[0]' "$PASTE_LOG"
    }
    auto_hook() {
        identity_hook "$CMUX_WORKSPACE_ID" "$old" agy PreInvocation "$(jq -nc --arg sid "$1" '{conversationId:$sid}')"
    }
    task_event="$(cmux-municate send agy-bound 'original task')"
    header="$(event_header "$task_event")"
    wrong_target="$(event_header "$(in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate send sender 'other task')")"
    cp "$identity_bus/sessions.json" "$scratch/rebind-before"
    transcript agy-automatic '{"type":"METADATA"}' '{' "$(user_input "$(printf '<USER_REQUEST>\n%s\n</USER_REQUEST>' "$header")")"
    auto_hook agy-automatic
    check_binding agy-bound "$old" agy-automatic
    jq -e --slurpfile before "$scratch/rebind-before" '. == ($before[0] | .meta["agy-bound"].session_id = "agy-automatic")' "$identity_bus/sessions.json" >/dev/null
    identity_hook "$CMUX_WORKSPACE_ID" "$old" agy Stop '{"conversationId":"agy-automatic"}'
    delivered="$(cmux-municate send agy-bound 'after automatic rebind')"
    check_paste "$delivered" "$old"
    outbound="$(in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate send sender 'outbound after automatic rebind')"
    jq -se --arg id "$outbound" 'last | .id == $id and .from == "agy-bound"' "$identity_bus/bus.jsonl" >/dev/null
    echo 'ok - T6 AGY first user input rebind and bidirectional delivery'

    cp "$identity_bus/sessions.json" "$scratch/rebind-before"
    no_auto_rebind() {
        local sid="$1"; shift
        transcript "$sid" "$@"
        auto_hook "$sid"
        cmp "$scratch/rebind-before" "$identity_bus/sessions.json"
        blocked_send in_pane "$CMUX_WORKSPACE_ID" "$old" cmux-municate send sender 'must stay blocked'
        grep -Fq 'source session identity does not match its registration' "$scratch/error"
    }
    no_auto_rebind ordinary-first "$(user_input 'unrelated first input')" "$(user_input "$header")"
    no_auto_rebind quoted-header "$(user_input "quoted inline: $header")"
    no_auto_rebind other-target "$(user_input "$wrong_target")"
    no_auto_rebind other-type "$(user_input "${header/send/ask}")"
    no_auto_rebind other-channel "$(user_input "${header% state-dir=*} channel=other]")"
    identity_hook "$CHILD_WORKSPACE" "$moved" agy SessionStart '{"conversationId":"agy-automatic"}'
    no_auto_rebind live-elsewhere "$(user_input "$header")"
    echo 'ok - T7 later input, quoted or mismatched doorbells, and live-pane takeover blocked'
)
echo 'ok - cmux identity binding, unique and cold rebind, blocked spoofing, safe redelivery and stale init'

seed_registry() {
    local directory="$1" size="$2" now
    now="$(date +%s)"
    mkdir -p "$directory"
    jq -n --argjson size "$size" --argjson now "$now" '
        reduce range($size) as $i ({sessions:{},meta:{}};
            ("session-" + ($i|tostring)) as $name |
            .sessions[$name] = ("opencode:ses_seed" + ($i|tostring)) |
            .meta[$name] = {registered_at:($now - $size + $i)})
    ' > "$directory/sessions.json"
    : > "$directory/bus.jsonl"
}
registry_fixture="$scratch/registry-fixture"
seed_registry "$registry_fixture" 30
: > "$CMUX_LOG"
cmux-municate --state-dir "$registry_fixture" dismiss --all-in-channel >/dev/null
[ ! -e "$registry_fixture/.last_prune" ] && [ ! -s "$CMUX_LOG" ]
seed_registry "$registry_fixture" 31
jq '.meta["session-0"].registered_at = 1 | .meta["session-1"].registered_at = 1 |
    .sessions.closed = "surface:99" | del(.sessions["session-2"], .meta["session-2"])' \
    "$registry_fixture/sessions.json" > "$scratch/prepared"
mv "$scratch/prepared" "$registry_fixture/sessions.json"
printf '%s\n' '{"type":"ask","id":"89abcdef","from":"session-1","to":"session-3","ts":"2000-01-01T00:00:00Z","status":"open"}' > "$registry_fixture/bus.jsonl"
: > "$API_LOG"
echo '31-entry fixture (real/user/sys):'
time -p cmux-municate --state-dir "$registry_fixture" dismiss --all-in-channel >/dev/null
[ "$(grep -c 'rpc system.tree' "$CMUX_LOG")" = 1 ] && [ ! -s "$API_LOG" ]
jq -e '.sessions | has("session-1") and (has("closed") or has("session-0") | not)' "$registry_fixture/sessions.json" >/dev/null
jq -e 'keys == ["session-0"]' "$registry_fixture/archived.json" >/dev/null
cmux-municate --state-dir "$registry_fixture" send session-0 send revived >/dev/null
jq -e '.sessions["session-0"] == "opencode:ses_seed0"' "$registry_fixture/sessions.json" >/dev/null
jq -e 'length == 0' "$registry_fixture/archived.json" >/dev/null
seed_registry "$registry_fixture" 61
: > "$CMUX_LOG"
cmux-municate --state-dir "$registry_fixture" dismiss --all-in-channel >/dev/null
[ ! -s "$CMUX_LOG" ]
printf '0\n' > "$registry_fixture/.last_prune"
jq -n '[range(5000) | {key:("cold-" + tostring),value:{address:"opencode:ses_old",meta:{},archived_at:.}}] | from_entries' > "$registry_fixture/archived.json"
: > "$API_LOG"
echo '61-entry fixture (real/user/sys):'
time -p cmux-municate --state-dir "$registry_fixture" dismiss --all-in-channel >/dev/null
[ "$(grep -c 'rpc system.tree' "$CMUX_LOG")" = 1 ] && [ ! -s "$API_LOG" ]
jq -e '.sessions | length == 60 and (has("session-0") | not)' "$registry_fixture/sessions.json" >/dev/null
jq -e 'length == 5000 and has("session-0") and (has("cold-0") | not)' "$registry_fixture/archived.json" >/dev/null
jq '.expired = {address:"opencode:ses_dead_archived",meta:{},archived_at:0}' \
    "$registry_fixture/archived.json" > "$scratch/prepared"
mv "$scratch/prepared" "$registry_fixture/archived.json"
expect_exit 1 cmux-municate --state-dir "$registry_fixture" send expired send test
grep -q 'archived session.*has expired' "$scratch/error"
jq -e 'has("expired") | not' "$registry_fixture/archived.json" >/dev/null
echo 'ok - 30/24h/3d/60 pruning, protected asks, 5000 FIFO and revival'

parallel_registry="$scratch/parallel-registry"
seed_registry "$parallel_registry" 31
jq -c '.meta["session-0"].registered_at = 1 | .meta["session-1"].registered_at = 1 |
    .meta["session-2"].registered_at = 1' "$parallel_registry/sessions.json" > "$scratch/prepared"
mv "$scratch/prepared" "$parallel_registry/sessions.json"
jq -nc '
    {from:"session-5",to:"session-4",ts:"2000-01-01T00:00:00Z",status:"done",type:"send",ref:null} as $base |
    ($base + {id:"a0000000"}),
    ($base + {id:"a0000001",ref:"a0000000",from:"session-0",status:"open",type:"ask"}),
    ($base + {id:"a0000002",ref:"a0000000",from:"session-1",status:"open",type:"ask"}),
    ($base + {id:"a0000003",ref:"a0000001",from:"session-4",to:"session-0",type:"answer"}),
    ($base + {id:"b0000000"}),
    ($base + {id:"b0000001",ref:"b0000000",from:"session-2",status:"open",type:"ask"}),
    ($base + {id:"b0000002",ref:"b0000000",from:"session-4",to:"session-2",type:"answer"})
' > "$parallel_registry/bus.jsonl"
cmux-municate --state-dir "$parallel_registry" dismiss --all-in-channel >/dev/null
jq -e '.sessions | has("session-1") and (has("session-0") or has("session-2") | not)' "$parallel_registry/sessions.json" >/dev/null
jq -e 'keys == ["session-0","session-2"]' "$parallel_registry/archived.json" >/dev/null
echo 'ok - pruning protects a same-root open ask and archives legacy-closed participants'

probe_fixture="$scratch/probe-fixture"
seed_registry "$probe_fixture" 13
jq '.sessions += {cached:"opencode:ses_cached", archived:"opencode:ses_archived", unknown:"opencode:ses_unknown", closed:"surface:99"}' \
    "$probe_fixture/sessions.json" > "$scratch/prepared"
mv "$scratch/prepared" "$probe_fixture/sessions.json"
: > "$API_LOG"; : > "$CMUX_LOG"
export FAKE_SESSIONS='{"data":[{"id":"ses_cached","time":{}},{"id":"ses_archived","time":{"archived":1}}]}'
TRACK_PROBES=1 cmux-municate --state-dir "$probe_fixture" roster --prune --json |
    jq -e 'any(.sessions[]; .name == "unknown" and .unknown) and any(.sessions[]; .name == "cached" and .live)' >/dev/null
jq -se 'map(select(.action == "session.list")) | length == 1' "$API_LOG" >/dev/null
jq -se 'reduce .[] as $e ({active:0,peak:0,count:0};
    if $e.action == "session.get" then .active += 1 | .count += 1 | .peak = ([.peak,.active] | max)
    elif $e.action == "probe.finished" then .active -= 1 else . end) | .count == 14 and .peak == 12 and .active == 0' "$API_LOG" >/dev/null
[ "$(grep -c 'rpc system.tree' "$CMUX_LOG")" = 1 ]
jq -e '.sessions | has("cached") and has("unknown") and (has("archived") or has("closed") | not)' "$probe_fixture/sessions.json" >/dev/null
echo 'ok - session.list hits, 12-wide fallback, and authoritative prune'

mkdir -p "$HOME/.local/bin" "$HOME/.agents" "$HOME/.claude" "$HOME/.gemini/config"
printf '%s\n' '{"unrelated":{}}' > "$HOME/.gemini/config/hooks.json"
"$repo/install.sh"
[ -L "$HOME/.local/bin/cmux-municate" ]
[ ! -e "$XDG_CONFIG_HOME/opencode/tui-plugins" ] && [ ! -e "$XDG_CONFIG_HOME/cmux-municate" ]
CMUX_MUNICATE_CONFIG_FILE="$scratch/override/config.json" "$repo/install.sh" --init-config
cmp "$repo/examples/config.json" "$scratch/override/config.json"
unset CMUX_MUNICATE_CONFIG_FILE
"$repo/install.sh" --init-config
cmp "$repo/examples/config.json" "$XDG_CONFIG_HOME/cmux-municate/config.json"
[ ! -e "$XDG_CONFIG_HOME/cmux-municate/profiles.json" ] && [ ! -e "$XDG_CONFIG_HOME/cmux-municate/harnesses.json" ]
printf '%s\n' '{"default_role":"custom"}' > "$XDG_CONFIG_HOME/cmux-municate/config.json"
mkdir -p "$HOME/.grok/hooks"
printf '%s\n' '{"hooks":{}}' > "$HOME/.grok/hooks/cmux-session.json"
"$repo/install.sh" --all >/dev/null
grok_hooks="$HOME/.grok/hooks/cmux-municate.json"
jq -e '.hooks | keys == ["Notification","PreToolUse","SessionEnd","SessionStart","Stop","StopCancelled","StopFailure","UserPromptSubmit"]' "$grok_hooks" >/dev/null
jq -e 'all(.hooks | to_entries[]; .value == [{hooks:[{type:"command",timeout:3,command:("cmux-municate deliver --grok-hook " + .key)}]}])' "$grok_hooks" >/dev/null
cp "$grok_hooks" "$scratch/grok-installed"
rm "$grok_hooks"
"$repo/install.sh" --install-grok-hooks
"$repo/install.sh" --install-grok-hooks
cmp "$scratch/grok-installed" "$grok_hooks"
for target in "$HOME/.claude" "$HOME/.gemini" "$HOME/.agents" "$XDG_CONFIG_HOME/opencode"; do
    [ -L "$target/skills/cmux-municate" ] || fail "missing Skill at $target"
done
jq -e '.unrelated == {} and (."cmux-municate" | length == 6)' "$HOME/.gemini/config/hooks.json" >/dev/null
[ -L "$XDG_CONFIG_HOME/opencode/tui-plugins/cmux-municate-ui" ]
"$repo/install.sh" --uninstall
"$repo/install.sh" --uninstall
[ ! -e "$grok_hooks" ]
jq -e '. == {hooks:{}}' "$HOME/.grok/hooks/cmux-session.json" >/dev/null
[ ! -L "$HOME/.local/bin/cmux-municate" ] && [ ! -L "$XDG_CONFIG_HOME/opencode/tui-plugins/cmux-municate-ui" ]
jq -e '.default_role == "custom"' "$XDG_CONFIG_HOME/cmux-municate/config.json" >/dev/null
jq -e 'keys == ["unrelated"]' "$HOME/.gemini/config/hooks.json" >/dev/null
[ -f "$BUS/sessions.json" ]
echo 'ok - installer defaults, optional assets, idempotent install/uninstall and user config preservation'
