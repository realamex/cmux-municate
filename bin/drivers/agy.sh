# Modified from 0xNekr/cmux-bus (Apache-2.0) by realamex, 2026.
municate_agy_footer() {
    awk '
        /^[[:space:]]*───[─[:space:]]*$/ {
            if (previous && count == 1 && input ~ /^[[:space:]]*>/) {
                footer = input ORS $0; complete = 1
            } else if (count > 0) {
                footer = ""; complete = 0
            }
            previous = 1; count = 0; next
        }
        previous {
            count++
            if (count == 1) input = $0
            if (complete) footer = footer ORS $0
        }
        END { if (complete) print footer; else exit 1 }
    '
}

municate_agy_dialog() {
    grep -qiE '\[cmux:dialog\]|(^|[^[:alnum:]_])(allow|approve|deny|permission)([^[:alnum:]_]|$)|enter[[:space:]]+to[[:space:]]+confirm|\[y/n\]'
}

municate_agy_safe_footer() {
    local screen footer prompt
    screen="$(cmux read-screen --surface "$1" --lines 20 2>/dev/null)" || return 1
    footer="$(municate_agy_footer <<< "$screen")" || return 1
    grep -qiF '[cmux:dialog]' <<< "$screen" && return 1
    # agy renders these exact help labels in its empty prompt before typing.
    prompt="${footer%%$'\n'*}"
    grep -qE '^[[:space:]]*>[[:space:]]*((Plan mode: research & plan only|Accept-edits mode: file edits auto-approved|Auto mode: edits & safe commands auto-approved)( \(shift\+tab to cycle\))?)?[[:space:]]*$' <<< "$prompt" || return 1
    municate_agy_dialog <<< "${footer#*$'\n'}" && return 1
    printf '%s\n' "$footer"
}

agy_try_paste() {
    local surface="$1" text="$2" state="$3" allow_force="${4:-false}" workspace="${5:-}" sid="${6:-}" footer status=0
    municate_agy_safe_footer "$surface" >/dev/null || return 1
    [ -z "$sid" ] || [ "$(municate_pane_session_id agy "$workspace" "$surface")" = "$sid" ] || return 5
    municate_cmux_try_paste "$surface" "$text" || status=$?
    if [ "$status" -ne 1 ] || [ "$allow_force" != true ] ||
        [[ "$CMUX_MUNICATE_PASTE_OUTPUT" != *'waiting on a question or dialog'* ]]; then
        return "$status"
    fi
    footer="$(municate_agy_safe_footer "$surface")" || return 1
    grep -qiF 'esc to cancel' <<< "$footer" &&
        grep -qiE '(plan|auto|accept.edits)[[:space:]]+·' <<< "$footer" &&
        grep -qE '^[[:space:]]*>[[:space:]]*$' <<< "${footer%%$'\n'*}" &&
        jq -e '.state == "busy"' "$state" >/dev/null 2>&1 || return 1
    [ -z "$sid" ] || [ "$(municate_pane_session_id agy "$workspace" "$surface")" = "$sid" ] || return 5
    municate_cmux_try_paste "$surface" "$text" --force
}

agy_deliver() {
    local surface="$1" text="$2" event="$3" workspace="$4"
    municate_hook_enqueue agy "$workspace" "$surface" "$text" "$event" "$(municate_pending_dir "$workspace")/$surface.state" "${5:-}"
}

municate_pending_dir() {
    printf '%s/cmux-municate/pending/%s\n' "$(municate_state_home)" "$1"
}

agy_initial_doorbell() {
    local sid="$1" brain="${AGY_BRAIN_DIR:-$HOME/.gemini/antigravity-cli/brain}"
    [[ "$sid" =~ ^[A-Za-z0-9_-]+$ ]] || return 1
    head -n 10 "$brain/$sid/.system_generated/logs/transcript.jsonl" | jq -nRer '
        first(inputs | fromjson? | objects | select(.type == "USER_INPUT")) |
        first(.content | strings | split("\n")[] | capture(
            "^\\[cmux-municate (?<kind>send|ask|answer|block) · (?<from>[a-zA-Z0-9_-]+) · (?<id>[A-Za-z0-9]+)(?: ref=[^ \\]]+)?(?: (?<bus>(?:channel|state-dir)=.+))?\\]$") ) |
        [.kind,.from,.id,(.bus // "")] | join("\t")'
}

municate_agy_hook() (
    local hook="$1" payload="$2" workspace="${CMUX_WORKSPACE_ID:-}" surface="${CMUX_SURFACE_ID:-}"
    local dir state_file tmp conversation state previous current
    [[ "$workspace" =~ ^[[:xdigit:]-]+$ && "$surface" =~ ^[[:xdigit:]-]+$ ]] || return 0
    dir="$(municate_pending_dir "$workspace")"
    state_file="$dir/$surface.state"
    conversation="$(jq -r '.conversationId // .conversation // empty | strings' <<< "$payload" 2>/dev/null || true)"
    mkdir -p "$dir" || return 1
    AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
    CMUX_MUNICATE_LOCK_TIMEOUT_SECS=1 agent_operation_lock "$state_file.lock" || return 1
    current="$(jq -r '.session_id // .conversation // empty' "$state_file" 2>/dev/null || true)"
    if [ "$hook" != SessionStart ] && jq -e '.state == "ended"' "$state_file" >/dev/null 2>&1; then return 0; fi
    if [ -z "$conversation" ]; then
        case "$hook" in
            SessionStart) ;;
            Notification|Stop|turn-completion|SessionEnd)
                conversation="$current";;
            *) return 0;;
        esac
    fi
    case "$hook" in
        Notification|Stop|turn-completion|SessionEnd)
            [ -z "$current" ] || [ "$conversation" = "$current" ] || return 0;;
    esac
    case "$hook" in
        SessionStart) state=idle;;
        PreInvocation)
            state=busy
            previous="$(jq -r --arg c "$conversation" 'select(.conversation == $c or .conversation == "") | .state' "$state_file" 2>/dev/null || true)"
            # A tool invocation alone cannot dismiss a known or unclassified prompt.
            [ "$previous" != blocked ] || state=blocked
            ;;
        Notification) state=blocked;;
        Stop|turn-completion)
            jq -e '.fullyIdle != false and .continuationActive != true' >/dev/null <<< "$payload" || return 0
            state=idle
            ;;
        SessionEnd)
            state=ended
            ;;
        *) return 2;;
    esac
    tmp="$(mktemp "$dir/.state.XXXXXX")" || return 1
    trap 'rm -f "$tmp"; agent_operation_unlock' EXIT
    jq -nc --arg state "$state" --arg c "$conversation" '{state:$state,session_id:$c,conversation:$c}' > "$tmp" &&
        mv -f "$tmp" "$state_file" || return 1
    agent_operation_unlock
    if [ "$state" != ended ]; then
        municate_bind_pane_hook agy "$workspace" "$surface" "$conversation" "$state_file" || true
    fi

    case "$hook" in
        SessionEnd)
            if [ "${CMUX_MUNICATE_NO_ASYNC_NOTIFY:-0}" != 1 ]; then
                nohup "$CMUX_MUNICATE_BIN" deliver --drain-agy "$workspace" "$surface" ended </dev/null >/dev/null 2>&1 &
            fi
            ;;
        Stop|turn-completion)
            if [ "${CMUX_MUNICATE_NO_ASYNC_NOTIFY:-0}" != 1 ]; then
                nohup "$CMUX_MUNICATE_BIN" deliver --drain-agy "$workspace" "$surface" idle </dev/null >/dev/null 2>&1 &
            fi
            ;;
    esac
)

municate_hook_enqueue() (
    local driver="$1" workspace="$2" surface="$3" text="$4" event="$5" state="$6" expected_sid="${7:-}" dir bus key id tmp sid="" status=0
    [[ "$workspace" =~ ^[[:xdigit:]-]+$ && "$surface" =~ ^[[:xdigit:]-]+$ ]] || return 1
    dir="$(municate_pending_dir "$workspace")"
    bus="$(cd "$CMUX_MUNICATE_DIR" && pwd -P)" || return 1
    mkdir -p "$dir" || return 1
    AGENT_OPERATION_LOCKS=()
    AGENT_OPERATION_OWNER=""
    agent_operation_lock "$dir/lock" 60 || return 1
    if [ -n "$event" ]; then
        id="$(jq -er '.id' <<< "$event")" || return 1
        sid="$(municate_event_session_id "$bus" "$event")" || return 1
        if [ -n "$expected_sid" ] && { [ "$expected_sid" != "$sid" ] ||
            ! jq -e --argjson event "$event" --arg surface "$surface" '.sessions[$event.to] == $surface' "$bus/sessions.json" >/dev/null; }; then
            echo "$AGENT_CMD: recipient registration changed before paste; blocked" >&2
            return 1
        fi
        if [ -n "$sid" ] && [ "$(municate_pane_session_id "$driver" "$workspace" "$surface")" != "$sid" ]; then
            echo "$AGENT_CMD: recipient session identity changed before paste; blocked" >&2
            return 1
        fi
    else
        id="$text"
    fi
    key="$(printf '%s\n%s\n' "$bus" "$id" | shasum -a 256)" || return 1
    key="${key%% *}"
    [ ! -f "$dir/$surface.$key.json" ] || return 0
    local pending=("$dir/$surface."*.json)
    if [ -f "${pending[0]}" ]; then
        status=1
    else
        "${driver}_try_paste" "$surface" "$text" "$state" true "$workspace" "$sid" || status=$?
    fi
    case "$status" in
        0) return 0;;
        1) ;;
        5) echo "$AGENT_CMD: recipient session identity changed before paste; blocked" >&2; return 1;;
        *) cmux notify --surface "$surface" --title cmux-municate --body "$text" >/dev/null 2>&1 || true; return 1;;
    esac
    [ "${CMUX_MUNICATE_NO_ASYNC_NOTIFY:-0}" != 1 ] || return 1
    tmp="$(mktemp "$dir/.queue.XXXXXX")" || return 1
    if ! jq -nc --arg bus "$bus" --arg text "$text" --argjson event "${event:-null}" --arg sid "$sid" --arg driver "$driver" \
        '{bus:$bus,text:$text,event:$event,session_id:$sid,driver:$driver,queued_at:now}' > "$tmp" ||
        ! mv -f "$tmp" "$dir/$surface.$key.json"; then
        rm -f "$tmp"
        return 1
    fi
    municate_cmux_refresh_badge "$workspace" "$dir"
    nohup "$CMUX_MUNICATE_BIN" deliver "--drain-$driver" "$workspace" "$surface" retry </dev/null >/dev/null 2>&1 &
    disown 2>/dev/null || true
    echo "${AGENT_CMD}: delivery deferred for $surface: $text" >&2
)

# Returns 0 when nothing is waiting, 1 on a protected/temporarily unavailable surface.
municate_agy_drain() {
    municate_hook_drain agy "$1" "$2" "$3" "$2.state"
}

municate_hook_drain() (
    local driver="$1" workspace="$2" surface="$3" mode="$4" state_name="$5"
    local dir file bus text event status tree surface_ref tmp sid current_sid waiting=0 now state_lock=""
    [[ "$workspace" =~ ^[[:xdigit:]-]+$ && "$surface" =~ ^[[:xdigit:]-]+$ ]] || return 2
    dir="$(municate_pending_dir "$workspace")"
    [ -d "$dir" ] || return 0
    AGENT_OPERATION_LOCKS=()
    AGENT_OPERATION_OWNER=""
    agent_operation_lock "$dir/lock" 60 || return 1
    if [ "$mode" = ended ]; then
        state_lock="$dir/$state_name.lock"
        agent_operation_lock "$state_lock" || return 1
        # A new SessionStart may have superseded this detached teardown.
        if [ -f "$dir/$state_name" ] && ! jq -e '.state == "ended"' "$dir/$state_name" >/dev/null; then
            return 0
        fi
    elif [ "$mode" != ended ]; then
        tree="$(municate_cmux_tree 2>/dev/null)" || return 1
        surface_ref="$(jq -er --arg w "$workspace" --arg s "$surface" '
            first(.windows[].workspaces[] | select(.id == $w) | .panes[].surfaces[] | select(.id == $s) | (.ref // .id))
        ' <<< "$tree")" || mode=ended
    fi
    now="$(date +%s)"
    local pending=("$dir/$surface."*.json)
    while IFS= read -r file; do
        bus="$(jq -er '.bus' "$file")" || continue
        jq -e --arg driver "$driver" '(.driver // $driver) == $driver' "$file" >/dev/null || continue
        event="$(jq -c '.event // empty' "$file")" || continue
        if [ "$mode" = ended ] || [ ! -f "$bus/bus.jsonl" ] ||
            ! municate_event_pending "$bus" "$surface" "$surface_ref" "$event"; then
            rm -f "$file"
            continue
        fi
        text="$(jq -er '.text' "$file")" || continue
        sid="$(jq -r '.session_id // empty' "$file")" || continue
        current_sid="$(municate_event_session_id "$bus" "$event")" || continue
        sid="${sid:-$current_sid}"
        if [ -n "$sid" ] && { [ "$sid" != "$current_sid" ] || [ "$(municate_pane_session_id "$driver" "$workspace" "$surface")" != "$sid" ]; }; then
            waiting=1
            continue
        fi
        status=0
        if [ "$waiting" -eq 0 ]; then
            "${driver}_try_paste" "$surface" "$text" "$dir/$state_name" false "$workspace" "$sid" || status=$?
        else
            status=1
        fi
        case "$status" in
            0) rm -f "$file";;
            5) waiting=1;;
            3) rm -f "$file"; cmux notify --surface "$surface" --title cmux-municate --body "门铃已粘贴但未提交：$text" >/dev/null 2>&1 || true;;
            *)
                waiting=1
                if jq -e --argjson now "$now" '.notified != true and $now - .queued_at >= 60' "$file" >/dev/null; then
                    tmp="$(mktemp "$dir/.queue.XXXXXX")" || continue
                    if jq -c '.notified = true' "$file" > "$tmp" && mv -f "$tmp" "$file"; then
                        cmux notify --surface "$surface" --title cmux-municate --body "门铃仍待投递，可手动查看 cmux-municate inbox：$text" >/dev/null 2>&1 || true
                    else
                        rm -f "$tmp"
                    fi
                fi
                ;;
        esac
    done < <(if [ -f "${pending[0]}" ]; then
        jq -nr '[inputs | {file:input_filename, at:.queued_at}] | sort_by(.at)[] | .file' "${pending[@]}"
    fi)
    [ "$mode" != ended ] || rm -f "$dir/$state_name"
    if [ -n "$state_lock" ]; then agent_operation_unlock "$state_lock"; fi
    municate_cmux_refresh_badge "$workspace" "$dir"
    return "$waiting"
)

municate_event_pending() {
    local bus="$1" surface="$2" surface_ref="$3" event="$4"
    [ -n "$event" ] || return 0
    jq -e --argjson event "$event" --arg s "$surface" --arg r "$surface_ref" \
        '.sessions[$event.to] | . == $s or . == $r' "$bus/sessions.json" >/dev/null || return 1
    jq -e '.type == "ask"' <<< "$event" >/dev/null || return 0
    jq -Rse --argjson event "$event" "$MUNICATE_JQ_THREADS"'
        events | event_index as $m | open_asks($m) | has($event.id)
    ' "$bus/bus.jsonl" >/dev/null
}

agent_agy_model_available() {
    awk -F '\t' -v model="$1" '$1 == model { found=1 } END { exit !found }' <<< "$2"
}

agy_validate_model() {
    local executable="$1" explicit="$2" catalog="" candidate candidate_effort role_effort="$effort"
    shift 2
    if [ -n "$explicit" ]; then set -- "$explicit"; fi
    if [ -n "$executable" ]; then
        catalog="$("$executable" models)" || catalog=""
    fi
    for candidate in "$@"; do
        [ -n "$candidate" ] || continue
        model="${candidate%%#*}"
        effort="$role_effort"
        candidate_effort=""
        if [[ "$candidate" == *\#* ]]; then
            candidate_effort="${candidate#*#}"
            effort="$candidate_effort"
        fi
        if agent_agy_model_available "$model" "$catalog"; then return 0; fi
        if [ -n "$candidate_effort" ] && agent_agy_model_available "$model-$candidate_effort" "$catalog"; then
            model="$model-$candidate_effort"
            effort=""
            return 0
        fi
        if [ -n "$explicit" ]; then
            echo "cmux-municate spawn: agy model '$model' is unavailable; see 'agy models'" >&2
            return 2
        fi
        echo "cmux-municate spawn: warning: agy model '$candidate' unavailable; trying the next default" >&2
        model_fallback=true
    done
    model=""
    effort="$role_effort"
}

agy_wait_ready() {
    local surface="$1" timeout="$2" i
    for ((i = 0; i < timeout * 4; i++)); do
        municate_agy_safe_footer "$surface" >/dev/null && return 0
        sleep 0.25
    done
    return 1
}
