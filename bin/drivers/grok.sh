grok_try_paste() {
    local surface="$1" text="$2" state_file="$3" workspace="${5:-}" sid="${6:-}" screen
    jq -e '.state == "idle"' "$state_file" >/dev/null 2>&1 || return 1
    screen="$(cmux read-screen --surface "$surface" --lines 12 2>/dev/null)" || return 1
    # cmux may report Grok's input state as unknown even when it contains a draft.
    # Require the bottom composer to be empty and omit the busy/cancel footer.
    awk '
        /^[[:space:]]*╭─+╮[[:space:]]*$/ { rows=0; inside=1; idle=0; next }
        inside && /^[[:space:]]*╰.* Grok .*╯[[:space:]]*$/ {
            composer=(rows == 1 && empty); inside=0; next
        }
        inside {
            rows++
            empty=($0 ~ /^[[:space:]]*│[[:space:]]*❯[[:space:]]*(Build anything[[:space:]]+)?│[[:space:]]*$/)
            next
        }
        /[^[:space:]]/ { idle=(composer && /Ctrl\+\.:shortcuts/ && !/Ctrl\+c:cancel/) }
        END { exit !(idle && !inside) }
    ' <<< "$screen" || return 1
    # A prompt or permission hook may have fired while the screen was read.
    jq -e '.state == "idle"' "$state_file" >/dev/null 2>&1 || return 1
    [ -z "$sid" ] || [ "$(municate_pane_session_id grok "$workspace" "$surface")" = "$sid" ] || return 5
    municate_cmux_try_paste "$surface" "$text"
}

grok_deliver() {
    local surface="$1" text="$2" event="$3" workspace="$4"
    municate_hook_enqueue grok "$workspace" "$surface" "$text" "$event" \
        "$(municate_pending_dir "$workspace")/$surface.grok.state" "${5:-}"
}

municate_grok_drain() {
    municate_hook_drain grok "$1" "$2" "$3" "$2.grok.state"
}

municate_grok_hook() (
    local hook="$1" payload="$2" workspace="${CMUX_WORKSPACE_ID:-}" surface="${CMUX_SURFACE_ID:-}"
    local dir state_file tmp fields kind prompt_id state current current_prompt sid current_sid drain=""
    # Read only passive routing fields. Invalid payloads and child sessions have no effect.
    fields="$(jq -ce 'objects | select((.subagentType // "") == "")' <<< "$payload")" || return 0
    [[ "$workspace" =~ ^[[:xdigit:]-]+$ && "$surface" =~ ^[[:xdigit:]-]+$ ]] || return 0
    dir="$(municate_pending_dir "$workspace")"
    state_file="$dir/$surface.grok.state"

    case "$hook" in
        SessionStart) state=idle; drain=idle;;
        UserPromptSubmit|PreToolUse) state=busy;;
        Notification)
            kind="$(jq -r '.notificationType // empty' <<< "$fields")"
            case "$kind" in
                permission_prompt) state=blocked;;
                idle_prompt) state=idle; drain=idle;;
                *) return 0;;
            esac
            ;;
        Stop)
            jq -e '.reason == "end_turn"' <<< "$fields" >/dev/null || return 0
            state=idle; drain=idle
            ;;
        StopCancelled|StopFailure) state=idle; drain=idle;;
        SessionEnd) state=ended; drain=ended;;
        *) return 0;;
    esac

    mkdir -p "$dir" || return 1
    AGENT_OPERATION_LOCKS=()
    AGENT_OPERATION_OWNER=""
    # Avoid waiting on cmux I/O under the workspace queue lock in a lifecycle hook.
    CMUX_MUNICATE_LOCK_TIMEOUT_SECS=1 agent_operation_lock "$state_file.lock" || return 1
    prompt_id="$(jq -r '.promptId // empty | strings' <<< "$fields")"
    current="$(jq -c 'objects' "$state_file" 2>/dev/null)" || current='{}'
    current_prompt="$(jq -r '.promptId // empty' <<< "$current")"
    sid="$(jq -r '.sessionId // .session_id // empty | strings' <<< "$fields")"
    current_sid="$(jq -r '.session_id // empty' <<< "$current")"
    if [ "$hook" != SessionStart ]; then
        if jq -e '.state == "ended"' <<< "$current" >/dev/null; then return 0; fi
        case "$hook" in
            SessionEnd|Stop|StopCancelled|StopFailure)
                if [ -n "$sid" ] && [ -n "$current_sid" ] && [ "$sid" != "$current_sid" ]; then return 0; fi;;
        esac
        sid="${sid:-$current_sid}"
    fi
    case "$hook" in
        SessionStart) prompt_id="";;
        UserPromptSubmit|PreToolUse)
            if jq -e '.state == "blocked"' <<< "$current" >/dev/null; then state=blocked; fi
            if [ "$hook" = PreToolUse ]; then prompt_id="$current_prompt"; fi
            ;;
        Stop|StopCancelled|StopFailure)
            if [ -n "$prompt_id" ] && [ -n "$current_prompt" ] && [ "$prompt_id" != "$current_prompt" ]; then
                return 0
            fi
            prompt_id="$current_prompt"
            ;;
        *) prompt_id="$current_prompt";;
    esac
    tmp="$(mktemp "$dir/.grok-state.XXXXXX")" || return 1
    trap 'rm -f "$tmp"; agent_operation_unlock' EXIT
    jq -nc --arg state "$state" --arg id "$prompt_id" --arg sid "$sid" '{state:$state,promptId:$id,session_id:$sid}' > "$tmp" &&
        mv -f "$tmp" "$state_file" || return 1
    agent_operation_unlock
    if [ "$state" != ended ]; then
        municate_bind_pane_hook grok "$workspace" "$surface" "$sid" "$state_file" || true
    fi

    if [ -n "$drain" ] && [ "${CMUX_MUNICATE_NO_ASYNC_NOTIFY:-0}" != 1 ]; then
        nohup "$CMUX_MUNICATE_BIN" deliver --drain-grok "$workspace" "$surface" "$drain" </dev/null >/dev/null 2>&1 &
    fi
)

grok_validate_model() {
    local executable="$1" explicit="$2" catalog candidate
    shift 2
    catalog="$("$executable" models | awk '
        /^  - [^[:space:]]+$/ { print $2 }
        /^  \* [^[:space:]]+ \(default\)$/ { print $2 }
    ')" || catalog=""
    if [ -z "$catalog" ]; then
        if [ -n "$explicit" ]; then
            printf 'cmux-municate spawn: warning: grok model catalog unavailable; passing --model to grok without validation\n' >&2
            model="$explicit"
        else
            printf 'cmux-municate spawn: warning: grok model catalog unavailable; using CLI default\n' >&2
            model=""
            model_fallback=true
        fi
        return 0
    fi

    if [ -n "$explicit" ]; then set -- "$explicit"; fi
    for candidate in "$@"; do
        [ -n "$candidate" ] || continue
        if grep -Fxq -- "$candidate" <<< "$catalog"; then
            model="$candidate"
            return 0
        fi
        if [ -n "$explicit" ]; then
            printf "cmux-municate spawn: grok model '%s' is unavailable; see 'grok models'\n" "$candidate" >&2
            return 2
        fi
        printf "cmux-municate spawn: warning: grok model '%s' unavailable; trying the next default\n" "$candidate" >&2
        model_fallback=true
    done
    model=""
}
