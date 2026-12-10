# Modified from 0xNekr/cmux-bus (Apache-2.0) by realamex, 2026.
municate_live_surfaces() {
    local output
    if output="$(municate_terminal_inventory 2>/dev/null)"; then
        awk -F '\t' 'NF >= 2 { print $2; if ($3 != "") print $3 }' <<< "$output"
        return
    fi
    # The compatibility fallback is scoped to the caller's workspace.
    [ "${1:-}" != confirmed ] || return 2
    if ! output="$(cmux --id-format both surface-health 2>&1)"; then
        if printf '%s' "$output" | grep -qiE 'operation not permitted|permission denied|sandbox'; then
            echo "${AGENT_CMD}: cmux access denied by the sandbox (Unix socket)" >&2
        else
            echo "${AGENT_CMD}: cmux surface-health failed: $output" >&2
        fi
        return 0
    fi
    printf '%s\n' "$output" | awk '/type=terminal/ {print $2}'
}

# 0: submitted, 1: conflict, 2: unsupported, 3: partially pasted, 4: other failure.
municate_cmux_try_paste() {
    local surface="$1" text="$2" status=0
    shift 2
    CMUX_MUNICATE_PASTE_OUTPUT="$(cmux paste --surface "$surface" --submit "$@" "$text" 2>&1)" || status=$?
    case "$CMUX_MUNICATE_PASTE_OUTPUT" in
        *'holds text someone is typing'*|*'waiting on a question or dialog'*) return 1;;
        *'text was pasted but the submit key was not sent'*) return 3;;
    esac
    if [ "$status" -eq 0 ] && [ -n "$CMUX_MUNICATE_PASTE_OUTPUT" ]; then
        return 0
    fi
    # Some cmux versions exit successfully without a response for unsupported verbs.
    if { [ "$status" -eq 0 ] && [ -z "$CMUX_MUNICATE_PASTE_OUTPUT" ]; } ||
        grep -qiE '(unknown|unrecognized) (command|option|flag).*(paste|submit)' <<< "$CMUX_MUNICATE_PASTE_OUTPUT"; then
        return 2
    fi
    return 4
}

generic_deliver() {
    local surface="$1" text="$2" event="${3:-}" mode="${4:-doorbell}" workspace attempt status sid
    for attempt in 1 2 3; do
        sid="$(municate_event_session_id "$CMUX_MUNICATE_DIR" "$event")" || return 1
        if [ -n "$sid" ]; then
            echo "$AGENT_CMD: recipient now has a session binding; generic delivery blocked" >&2
            return 1
        fi
        status=0
        municate_cmux_try_paste "$surface" "$text" || status=$?
        case "$status" in
            0) return 0;;
            2)
                if cmux send --surface "$surface" "${text//$'\n'/ }" >/dev/null &&
                    sleep "${CMUX_MUNICATE_ENTER_DELAY:-0.15}" &&
                    cmux send-key --surface "$surface" Enter >/dev/null; then
                    return $?
                fi
                break
                ;;
            3) break;;  # Typing again would duplicate the pasted draft.
        esac
        [ "$attempt" -eq 3 ] || sleep 0.5
    done
    if [ "$status" -eq 1 ] && [ "$mode" = doorbell ] && [ "${CMUX_MUNICATE_NO_ASYNC_NOTIFY:-0}" != 1 ]; then
        if workspace="$(municate_cmux_tree 2>/dev/null | jq -er --arg surface "$surface" '
            first(.windows[].workspaces[] |
                select(any(.panes[].surfaces[]; .id == $surface or .ref == $surface)) | .id)')"; then
            nohup "$CMUX_MUNICATE_BIN" deliver --retry-doorbell "$workspace" "$surface" "$text" "$event" "$CMUX_MUNICATE_DIR" </dev/null >/dev/null 2>&1 &
            disown 2>/dev/null || true
            echo "${AGENT_CMD}: delivery deferred for $surface: $text" >&2
            return 0
        fi
    fi
    echo "${AGENT_CMD}: could not submit to $surface: $CMUX_MUNICATE_PASTE_OUTPUT" >&2
    cmux notify --surface "$surface" --title cmux-municate --body "$text" >/dev/null 2>&1 || true
    return 1
}

# Serialize badge updates so one finished doorbell cannot clear another's badge.
municate_cmux_refresh_badge() {
    local workspace="$1" dir="$2" pending=("$2"/doorbell-* "$2"/*.json) marker sender
    for marker in "${pending[@]}"; do
        [ -f "$marker" ] || continue
        case "$marker" in
            *.json) sender="$(jq -r '.event.from // "cmux-municate"' "$marker")";;
            *) sender="$(cat "$marker")";;
        esac
        cmux set-status cmux-municate-pending "待投递门铃 ($sender)" \
            --workspace "$workspace" --color '#FF9F0A' >/dev/null 2>&1 || true
        return 0
    done
    cmux clear-status cmux-municate-pending --workspace "$workspace" >/dev/null 2>&1 || true
}

municate_cmux_pending_badge() (
    local workspace="$1" marker="$2" sender="${3:-}" dir
    dir="$(municate_state_home)/cmux-municate/pending/$workspace"
    mkdir -p "$dir" || return 1
    AGENT_OPERATION_LOCKS=()
    AGENT_OPERATION_OWNER=""
    agent_operation_lock "$dir/lock" 60 || return 1
    if [ -n "$sender" ]; then
        printf '%s\n' "$sender" > "$dir/$marker" || return 1
    else
        rm -f "$dir/$marker"
    fi
    municate_cmux_refresh_badge "$workspace" "$dir"
    agent_operation_unlock
    rmdir "$dir" 2>/dev/null || true
)

municate_cmux_retry_doorbell() {
    local workspace="$1" surface="$2" text="$3" event="${4:-}" bus="${5:-}" sender marker deadline status sid
    [[ "$workspace" =~ ^[a-fA-F0-9-]+$ ]] || return 2
    sender=cmux-municate
    if [[ "$text" =~ ^\[cmux-municate\ [a-z]+\ ·\ ([a-zA-Z0-9_-]+)\ ·\  ]]; then
        sender="${BASH_REMATCH[1]}"
    fi
    marker="doorbell-$$"
    deadline=$((SECONDS + 60))
    trap 'municate_cmux_pending_badge "$workspace" "$marker"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    municate_cmux_pending_badge "$workspace" "$marker" "$sender" || true
    while [ "$SECONDS" -lt "$deadline" ]; do
        sleep 1
        [ "$SECONDS" -le "$deadline" ] || break
        sid="$(municate_event_session_id "$bus" "$event")" || return 1
        [ -z "$sid" ] || return 1
        status=0
        municate_cmux_try_paste "$surface" "$text" || status=$?
        case "$status" in
            0) exit 0;;
            2|3) break;;
        esac
    done
    municate_cmux_pending_badge "$workspace" "$marker"
    trap - EXIT
    cmux notify --workspace "$workspace" --title cmux-municate \
        --body "门铃等待超时或未能提交，请手动执行 cmux-municate inbox：$text" >/dev/null 2>&1 || true
}


generic_wait_ready() {
    local surface="$1" timeout="$2" current previous="" i
    [ "${AGENT_SPAWN_SETTLE:-1}" != 0 ] || return 0
    for ((i = 0; i < timeout * 4; i++)); do
        current="$(cmux read-screen --surface "$surface" --lines 25 2>/dev/null || true)"
        [ -z "$current" ] || [ "$current" != "$previous" ] || return 0
        previous="$current"
        sleep 0.25
    done
    return 1
}

municate_cmux_place_workspace() {
    local workspace="$1" source
    source="$(
        municate_cmux_tree | jq -er --arg new "$workspace" \
            --arg surface "${CMUX_SURFACE_ID:-}" --arg fallback "${CMUX_WORKSPACE_ID:-}" \
            --arg uuid "^${municate_uuid_pattern}$" '
            def workspaces:
                .windows[] | .id as $window | .workspaces[]? | {window:$window, workspace:.};
            (first(workspaces | select($surface != "" and
                any(.workspace.panes[]?.surfaces[]?; .id == $surface or .ref == $surface))) //
             first(workspaces | select(.workspace.id == $fallback))) as $source |
            first(workspaces | select(.workspace.id == $new)) as $child |
            select(($new | test($uuid)) and ($child.window | strings | length > 0) and
                $child.window == $source.window and $new != $source.workspace.id) |
            $source.workspace.id | strings | select(test($uuid))
        '
    )" 2>/dev/null || return 0
    cmux reorder-workspace --workspace "$workspace" --after "$source" >/dev/null 2>&1 || true
}

generic_spawn() {
    local effort_flag effort mode_flag mode backend validation_driver validation_launch model_fallback=false
    local prompt_style launch launch_cmd model_flag model_style launch_word launch_args model_json
    local workspace_id target_dir direct_launch initial_id workspace_args
    local event_pattern prompt_command prompt_option workspace_output ws_out workspace attempts i
    local new_surface split_args surf_out pane_args caller_pane surface_ref boot_line
    local context_window=""
    local child_channel="" child_state_dir=""
    case "${CMUX_MUNICATE_FORWARD[0]}" in
        --channel) if [ "${CMUX_MUNICATE_FORWARD[1]}" != default ]; then child_channel="${CMUX_MUNICATE_FORWARD[1]}"; fi;;
        --state-dir) child_state_dir="${CMUX_MUNICATE_FORWARD[1]}";;
    esac
    local requested_workspace="$target_workspace"
    if [ "$driver" = grok ]; then
        context_window="$(agent_config_json | jq -r --arg h "$harness" --argjson role "$role_settings" '
            ($role.context_window | select(. != "")) // .harness_info[$h].default_context_window // "" |
            tostring | if test("[[:cntrl:]]") then error("context_window contains control characters") else . end
        ')" || return 2
    fi
    effort_flag="$(agent_harness_field "$harness" effort_flag)"
    effort="$(jq -r '.effort // empty' <<< "$role_settings")"
    mode_flag="$(agent_harness_field "$harness" mode_flag)"
    mode="${mode_override:-$(jq -r '.mode // empty' <<< "$role_settings")}"
    mode="${mode:-$(agent_harness_field "$harness" default_mode)}"
    case "$mode" in default|-) mode="";; esac
    [ -z "$mode" ] || [ -n "$mode_flag" ] || { echo 'cmux-municate spawn: Harness does not support --mode' >&2; return 2; }
    prompt_style="$(agent_harness_field "$harness" initial_prompt_style)"
    prompt_style="${prompt_style:-paste}"
    case "$prompt_style" in paste|positional|flag:?*) ;; *) echo 'cmux-municate spawn: invalid initial_prompt_style' >&2; return 2;; esac
    backend="$(agent_harness_field "$harness" backend_harness)"
    validation_driver="$driver"
    if [ -n "$backend" ]; then
        validation_driver="$(agent_harness_field "$backend" driver)"
    fi
    case "$explicit_model" in
        default|-) model="";;
        *)
            model="${explicit_model:-${role_model:-$default_model}}"
            if [ -n "$model" ] && agent_driver_has_hook "$validation_driver" validate_model; then
                validation_launch="$harness_bin"
                if [ -n "$backend" ]; then
                    validation_launch="$(agent_harness_find_bin "$backend" || true)"
                fi
                "${validation_driver}_validate_model" "$validation_launch" "$explicit_model" "$role_model" "$default_model" || return $?
            fi
            ;;
    esac
    local prefix
    prefix="$(agent_harness_field "$harness" model_prefix)"
    if [ -n "$model" ] && [ -n "$prefix" ] && [[ "$model" != "$prefix"* ]]; then
        model="$prefix$model"
    fi
    launch="$(agent_harness_field "$harness" launch)"
    read -r launch_word launch_args <<< "$launch"
    launch="$(printf '%q' "$harness_bin")${launch_args:+ $launch_args}"
    model_flag="$(agent_harness_field "$harness" model_flag)"
    model_style="$(agent_harness_field "$harness" model_style)"
    [ -n "$model_style" ] || model_style="flag"
    if [ -z "$model" ]; then
        launch_cmd="$launch"
    elif [ "$model_style" = "opencode" ]; then
        # The opencode TUI ignores --model; inject the model via inline config which
        # merges at local precedence. (OPENCODE_CONFIG_CONTENT, per opencode docs.)
        model_json="$(jq -nc --arg m "$model" '{model:$m}')"
        launch_cmd="OPENCODE_CONFIG_CONTENT=$(printf '%q' "$model_json") $launch"
    else
        launch_cmd="$launch ${model_flag:+$model_flag }$(printf '%q' "$model")"
    fi
    if [ -n "$effort_flag" ] && [ -n "$effort" ]; then
        launch_cmd="$launch_cmd $(printf '%q %q' "$effort_flag" "$effort")"
    fi
    [ -z "$mode" ] || launch_cmd="$launch_cmd $(printf '%q %q' "$mode_flag" "$mode")"
    # Resolve cross-workspace destinations from the same tree used for liveness.
    workspace_id=""
    target_dir="$(agent_harness_spawn_cwd "$harness")" || return 1
    direct_launch=0
    initial_id=""
    if [ "$new_workspace" -eq 1 ]; then
        workspace_title="${workspace_title:-${tab_title:-$name}}"
        workspace_args=(--name "$workspace_title" --cwd "$target_dir" --focus "$focus"
            --env "CMUX_MUNICATE_CHANNEL=$child_channel" --env "CMUX_MUNICATE_STATE_DIR=$child_state_dir")
        direct_launch=1
        workspace_args+=(--env "PATH=$AGENT_BIN_DIR:$PATH")
        if [ "$task_set" -eq 1 ] && [ "$prompt_style" != paste ]; then
            initial_id="$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
            event_pattern="^{\"id\":\"$initial_id\","
            prompt_command="prompt=\$($(printf '%q ' "$CMUX_MUNICATE_BIN" deliver "${CMUX_MUNICATE_FORWARD[@]}")--initial-prompt $initial_id) || exit 1"
            prompt_option=""
            case "$prompt_style" in flag:*) prompt_option="$(printf '%q' "${prompt_style#flag:}") ";; esac
            launch_cmd="i=0; until grep -q $(printf '%q' "$event_pattern") $(LC_ALL=C printf '%q' "$CMUX_MUNICATE_FILE"); do i=\$((i+1)); [ \"\$i\" -lt 120 ] || exit 1; sleep 0.25; done; $prompt_command; $launch_cmd $prompt_option\"\$prompt\""
        fi
        workspace_args+=(--command "$launch_cmd")
        # Keep the cmux process off a command-substitution stdout pipe.
        workspace_output="$(mktemp)"
        if ! cmux new-workspace "${workspace_args[@]}" > "$workspace_output"; then
            rm -f "$workspace_output"
            exit 1
        fi
        ws_out="$(cat "$workspace_output")"
        rm -f "$workspace_output"
        requested_workspace="$(printf '%s\n' "$ws_out" | grep -oE 'workspace:[0-9]+|[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}' | head -n1)" || true
        [ -n "$requested_workspace" ] || { echo "cmux-municate spawn: could not parse new workspace: $ws_out" >&2; return 1; }
    fi
    if [ -n "$requested_workspace" ]; then
        workspace=""
        attempts=1
        [ "$new_workspace" -eq 0 ] || attempts=20
        for ((i = 0; i < attempts; i++)); do
            if workspace="$(municate_resolve_workspace "$requested_workspace" | jq -ce --argjson created "$new_workspace" '
                select($created == 0 or any(.panes[] | select(.dock_scope == null) | .surfaces[]; .type == "terminal"))')"; then
                break
            fi
            [ "$new_workspace" -eq 0 ] || sleep 0.25
        done
        [ -n "$workspace" ] || {
            echo "cmux-municate spawn: could not resolve workspace '$requested_workspace'" >&2; return 1;
        }
        workspace_id="$(jq -er '.id' <<< "$workspace")"
    fi

    if [ "$new_workspace" -eq 1 ]; then
        new_surface="$(jq -er 'first(.panes[] | select(.dock_scope == null) | .surfaces[] | select(.type == "terminal") | .id)' <<< "$workspace")"
        municate_cmux_place_workspace "$workspace_id"
    else
        workspace_args=()
        [ -z "$workspace_id" ] || workspace_args=(--workspace "$workspace_id")
        if [ "$split_mode" -eq 1 ]; then
            split_args=()
            [ -n "$workspace_id" ] || split_args=(--surface "$my_address")
            surf_out="$(cmux new-split "$dir" ${workspace_args[@]+"${workspace_args[@]}"} \
                ${split_args[@]+"${split_args[@]}"} --focus "$focus")"
        else
            pane_args=()
            if [ -z "$workspace_id" ]; then
                caller_pane="$(cmux identify --id-format both 2>/dev/null | jq -r '.caller.pane_ref // .caller.pane_id // empty' 2>/dev/null || true)"
                [ -z "$caller_pane" ] || pane_args=(--pane "$caller_pane")
            fi
            surf_out="$(cmux new-surface --type terminal ${workspace_args[@]+"${workspace_args[@]}"} \
                ${pane_args[@]+"${pane_args[@]}"} --focus "$focus")"
        fi
        new_surface="$(printf '%s\n' "$surf_out" | grep -oE 'surface:[0-9]+' | head -n1)" || {
            echo "cmux-municate spawn: could not parse new surface from: $surf_out" >&2; exit 1;
        }
        if [ -n "$workspace_id" ] || municate_cmux_tree >/dev/null 2>&1; then
            surface_ref="$new_surface"
            for ((i = 0; i < 12; i++)); do
                if new_surface="$(municate_cmux_tree | jq -er --arg ws "$workspace_id" --arg surface "$surface_ref" '
                    first(.windows[].workspaces[] | select($ws == "" or .id == $ws) | .panes[].surfaces[] |
                        select(.type == "terminal" and .ref == $surface) | .id) // empty')"; then
                    break
                fi
                sleep 0.25
            done
            [ -n "$new_surface" ] || { echo "cmux-municate spawn: $surface_ref did not appear in system.tree" >&2; exit 1; }
        fi
    fi

    # Label the new agent's tab "<model> - <harness>" (override with --title, skip
    # with --no-rename). Best-effort: a rename failure must not abort the spawn.
    if [ "$no_rename" -eq 0 ]; then
        [ "$title_set" -eq 1 ] || tab_title="${model:-default} - $harness"
        cmux rename-tab --surface "$new_surface" "$tab_title" >/dev/null 2>&1 \
            || echo "cmux-municate spawn: warning: could not rename the tab" >&2
    fi

    if [ "$direct_launch" -eq 0 ]; then
        boot_line="cd $(printf '%q' "$target_dir") && export CMUX_MUNICATE_CHANNEL=$(printf '%q' "$child_channel") CMUX_MUNICATE_STATE_DIR=$(printf '%q' "$child_state_dir") PATH=$(printf '%q' "$AGENT_BIN_DIR"):\$PATH && $launch_cmd"
        generic_wait_ready "$new_surface" "$ready_timeout" || true
        generic_deliver "$new_surface" "$boot_line" '' bootstrap || return 1
    fi

    local meta id="" status=0 readiness_driver="$driver"
    meta="$(jq -nc --arg h "$harness" --arg m "${model:-default}" --arg by "$me" \
        --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson fallback "$model_fallback" '
        {harness:$h,route:"cmux",model:$m,caller:$by,spawned_at:$at} +
        (if $fallback then {model_fallback:true} else {} end)')"
    name="$(municate_register_target "$new_surface" "$name" "$meta")" || return 1
    if [ -z "$initial_id" ] && { [ "$task_set" -eq 1 ] || [ "$no_say" -eq 0 ]; }; then
        agent_driver_has_hook "$readiness_driver" wait_ready || readiness_driver=generic
        if ! "${readiness_driver}_wait_ready" "$new_surface" "$ready_timeout"; then
            echo "cmux-municate spawn: '$name' pane did not settle within ${ready_timeout}s" >&2
            [ "$readiness_driver" = generic ] || return 1
        fi
    fi
    if [ "$task_set" -eq 1 ]; then
        id="$(send_first_task "$new_surface")" || status=$?
    elif [ "$no_say" -eq 0 ]; then
        municate_deliver_session "$new_surface" "${say:-You are '$name' on the cmux bus. Run cmux-municate roster to see available sessions.}" || status=$?
    fi
    if [ "$status" -eq 0 ] && [ -n "$context_window" ]; then
        if [ -z "$workspace_id" ]; then
            workspace_id="$(municate_cmux_tree | jq -er --arg s "$new_surface" '
                first(.windows[].workspaces[] | select(any(.panes[].surfaces[]; .id == $s or .ref == $s)) | .id)
            ')" || return 1
        fi
        grok_deliver "$new_surface" "/context-window $context_window" '' "$workspace_id" || status=$?
    fi
    printf 'cmux-municate spawn: %s -> %s%s\n' "$name" "$new_surface" "${id:+ (event $id)}"
    return "$status"
}

generic_dismiss() {
    local address="$1" keep="$2" out close_out workspace
    if [ "$keep" -eq 1 ]; then
        printf 'left pane %s open\n' "$address"
        return 0
    fi
    if out="$(cmux close-surface --surface "$address" 2>&1)"; then
        printf 'closed pane %s\n' "$address"
        return 0
    fi
    if [[ "$out" == *'Cannot close the last surface'* ]]; then
        workspace="$(municate_cmux_tree 2>/dev/null | jq -r --arg a "$address" '
            first(.windows[].workspaces[] | select(any(.panes[].surfaces[]; .id == $a or .ref == $a)) | .id) // empty')" || workspace=""
        if [ -n "$workspace" ]; then
            if close_out="$(cmux close-workspace --workspace "$workspace" --force 2>&1)"; then
                printf 'closed workspace %s (pane %s)\n' "$workspace" "$address"
                return 0
            fi
            if [[ "$close_out" == *'unknown'* || "$close_out" == *'unrecognized'* ]] &&
                close_out="$(cmux close-workspace --workspace "$workspace" 2>&1)"; then
                printf 'closed workspace %s (pane %s)\n' "$workspace" "$address"
                return 0
            fi
            echo "cmux-municate dismiss: could not close workspace $workspace for $address: $close_out" >&2
            return 1
        fi
        echo "cmux-municate dismiss: could not close workspace for $address: $out" >&2
        return 1
    fi
    if municate_cmux_terminal "$address" >/dev/null 2>&1; then
        echo "cmux-municate dismiss: could not close pane $address: $out" >&2
        return 1
    fi
    printf 'pane %s already gone\n' "$address"
}
