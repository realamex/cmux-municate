# Modified from 0xNekr/cmux-bus (Apache-2.0) by realamex, 2026.
agent_opencode_find_bin() {
    agent_harness_find_bin opencode
}

agent_opencode_cache_bin() {
    if [ -z "${AGENT_OPENCODE_BIN_CACHE:-}" ]; then
        AGENT_OPENCODE_BIN_CACHE="$(agent_opencode_find_bin)" || return 1
    fi
}

agent_opencode_api() {
    agent_opencode_cache_bin || { echo "${AGENT_CMD}: OpenCode executable not found" >&2; return 1; }
    "$AGENT_OPENCODE_BIN_CACHE" api "$@"
}

municate_opencode_context_dir() {
    agent_opencode_api experimental.session.instructions.entry.list --param "sessionID=$1" 2>/dev/null |
        jq -er 'first(.data[]? | select(.key == "cmux-municate") | .value.bus_dir | strings | select(startswith("/")))' 2>/dev/null
}

municate_opencode_session_alive() {
    local sid="$1" response
    if ! response="$(agent_opencode_api session.get --param "sessionID=$sid" 2>&1)"; then
        [[ "$response" == 'HTTP 404 Not Found'* ]] && return 1
        if jq -e --arg sid "$sid" '._tag == "SessionNotFoundError" and .sessionID == $sid' >/dev/null 2>&1 <<< "$response"; then
            return 1
        fi
        echo "${AGENT_CMD}: could not check OpenCode session $sid: $response" >&2
        return 2
    fi
    jq -e --arg sid "$sid" '.data.id == $sid and (.data.time | type == "object")' >/dev/null <<< "$response" || return 2
    jq -e '.data.time.archived == null' >/dev/null <<< "$response" || return 1
    if [ "${2:-}" = title ]; then
        jq -r '.data.title | strings' <<< "$response"
    fi
}

agent_opencode_resolve_model() {
    local spec="$1" profile="$2" agent="$3" provider id variant config
    case "$spec" in
        default|-) return 0;;
        ?*)
            provider="${spec%%/*}"
            id="${spec#*/}"
            variant=""
            [[ "$id" != *\#* ]] || { variant="${id#*#}"; id="${id%%#*}"; }
            if [ "$provider" = "$spec" ] || [ -z "$provider" ] || [ -z "$id" ]; then
                echo "${AGENT_CMD}: expected OpenCode model provider/model[#variant]" >&2
                return 2
            fi
            jq -nc --arg p "$provider" --arg id "$id" --arg v "$variant" \
                '{providerID:$p,id:$id} + (if $v == "" then {} else {variant:$v} end)'
            ;;
        *)
            [ -n "$profile" ] || return 0
            config="${OPENCODE_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/opencode}/cli.json"
            jq -ce --arg profile "$profile" --arg agent "$agent" '
                first(.plugins[] | objects | select(.package | endswith("/prompt-toolbar")) |
                    .options.presets[] | select(.id == $profile) | .[$agent] |
                    select(.providerID and (.modelID // .id)) |
                    {providerID,id:(.modelID // .id)} + (if .variant then {variant} else {} end))
            ' "$config" || { echo "${AGENT_CMD}: no OpenCode profile '$profile' for '$agent' in $config" >&2; return 2; }
            ;;
    esac
}

municate_put_opencode_context() {
    local payload
    payload="$(jq -nc --arg name "$2" --arg bus "$CMUX_MUNICATE_DIR" '
        {value:({name:$name,bus_dir:$bus,route:"api"})}
    ')" || return 1
    agent_opencode_api experimental.session.instructions.entry.put --param "sessionID=${1#opencode:}" --param key=cmux-municate --data "$payload" >/dev/null
}


opencode_deliver() {
    local target="$1" text="$2" event="${3:-}" payload frame_bus="" limit size header content="" dir
    dir="$(printf '%q' "$CMUX_MUNICATE_DIR")"
    if [ -n "$event" ]; then
        # Existing callers may have self-registered, or last used another bus.
        local context_override="" context_dir=""
        if [ "${CMUX_MUNICATE_TRUST_CONTEXT_DIR:-}" != "$target" ] &&
            [ "$CMUX_MUNICATE_DIR" = "$(municate_root)/default" ]; then
            context_dir="$(municate_opencode_context_dir "${target#opencode:}" || true)"
            if [ -n "$context_dir" ] && [ "$context_dir" != "$CMUX_MUNICATE_DIR" ]; then
                context_override=1
            fi
        fi
        frame_bus="$(municate_frame_suffix "$context_override")"
        header="$(municate_frame_header "$event" "$frame_bus")" || return 1
        limit="${CMUX_MUNICATE_INLINE_MAX_BYTES:-32768}"
        if ! [[ "$limit" =~ ^[0-9]+$ ]] || ! [ "$limit" -ge 0 ] 2>/dev/null; then
            limit=32768
        fi
        size="$(jq '.body | utf8bytelength' <<< "$event")" || return 1
        if [ "$size" -gt "$limit" ]; then
            content="$(municate_external_body "$event" "$size")" || return 1
        fi
        payload="$(printf '%s\n' "$event" | jq -c --arg header "$header" --arg content "$content" '
            (if $content == "" then "\n\n" + .body else "\n" + $content end) as $body |
            {text:($header + $body),delivery:"queue",resume:true}
        ')" || return 1
    else
        payload="$(jq -nc --arg msg "$text" --arg dir "$dir" \
            '{text:($msg + "\n请立即执行 cmux-municate inbox --state-dir " + $dir + " 查看 inbox。"),delivery:"queue",resume:true}')" || return 1
    fi
    agent_opencode_api session.prompt --param "sessionID=${target#opencode:}" --data "$payload" >/dev/null || {
        echo "${AGENT_CMD}: OpenCode delivery failed for $target: $text" >&2
        return 1
    }
}

# 0: matching TUI, 1: no match, 2: cmux or process information unavailable.
agent_opencode_has_live_tui() {
    local match_dir="${1:-}" tree ttys processes pid tty args launch dir cwd arg skip after_options
    local -a argv
    tree="$(municate_cmux_tree 2>/dev/null)" || return 2
    ttys="$(jq -r '.windows[].workspaces[].panes[].surfaces[] |
        select(.type == "terminal") | .tty | strings | select(length > 0) | sub("^/dev/"; "")' <<< "$tree")" || return 2
    [ -n "$ttys" ] || return 1
    processes="$(ps -eo pid=,tty=,args=)" || return 2
    launch="${AGENT_OPENCODE_BIN_CACHE:-opencode}"
    launch="${launch##*/}"
    while read -r pid tty args; do
        case $'\n'"$ttys"$'\n' in *$'\n'"$tty"$'\n'*) ;; *) continue;; esac
        [ -n "$args" ] || continue
        read -r -a argv <<< "$args"
        case "${argv[0]##*/}" in opencode|"$launch") ;; *) continue;; esac
        case "${argv[1]:-}" in
            serve|acp|api|run|mcp|debug|auth|plugin|models|stats|session|service|reload|machine|pair|upgrade|update|uninstall|mini) continue;;
        esac
        [ -n "$match_dir" ] || return 0
        dir="" skip=0 after_options=0
        for arg in "${argv[@]:1}"; do
            if [ "$skip" -eq 1 ]; then skip=0; continue; fi
            if [ "$after_options" -eq 1 ]; then dir="$arg"; break; fi
            case "$arg" in
                --server|--session|-s|--prompt|--log-level|--completions) skip=1;;
                --) after_options=1;;
                -*) ;;
                *) dir="$arg"; break;;
            esac
        done
        if [[ "$dir" != /* ]]; then
            cwd="$(lsof -n -P -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')" || continue
            [ -n "$cwd" ] || continue
            dir="$cwd${dir:+/$dir}"
        fi
        dir="$(CDPATH= cd -- "$dir" 2>/dev/null && pwd -P)" || continue
        [ "$dir" != "$match_dir" ] || return 0
    done <<< "$processes"
    return 1
}

opencode_spawn() {
    local target_dir toolbar_preset model_json context payload created sid meta_model meta id result
    local tui_status=0
    opencode_mode="${opencode_mode:-plan}"
    target_dir="$(agent_harness_spawn_cwd "$harness")" || return 1
    toolbar_preset=""
    model_json=""
    if [ -n "$explicit_model" ]; then
        model_json="$(agent_opencode_resolve_model "$explicit_model" '' "$opencode_mode")" || return $?
    else
        toolbar_preset="$(jq -r --arg role "$role" '
            if has("toolbar_preset") then .toolbar_preset | strings else $role end
        ' <<< "$role_settings")"
        if [ -n "$toolbar_preset" ] &&
            ! model_json="$(agent_opencode_resolve_model '' "$toolbar_preset" "$opencode_mode" 2>/dev/null)"; then
            toolbar_preset=""
        fi
        if [ -z "$toolbar_preset" ]; then
            model_json="$(agent_opencode_resolve_model "${role_model:-$default_model}" '' "$opencode_mode")" || return $?
        fi
    fi
    tab_title="${tab_title:-$name ($opencode_mode)}"
    context="$(jq -nc --arg name "$name" --arg bus_dir "$CMUX_MUNICATE_DIR" \
        --arg profile "${toolbar_preset}" --arg from "${OPENCODE_SESSION_ID:-}" '
        {name:$name,bus_dir:$bus_dir,route:"api",profile:(if $profile == "" then null else $profile end)} +
        (if $from == "" then {} else {from_session:$from} end)')"
    payload="$(jq -nc --arg title "$tab_title" --arg agent "$opencode_mode" --arg directory "$target_dir" \
        --argjson model "${model_json:-null}" --argjson context "$context" \
        '{title:$title,agent:$agent,location:{directory:$directory},metadata:{"cmux-municate":$context}} +
         (if $model == null then {} else {model:$model} end)')"
    created="$(agent_opencode_api session.create --data "$payload")"
    sid="$(jq -er '.data.id | select(type == "string" and startswith("ses_"))' <<< "$created")"
    meta_model="$(jq -r 'if .data.model then .data.model | .providerID + "/" + .id + (if .variant then "#" + .variant else "" end) else "default" end' <<< "$created")"
    meta="$(jq -nc --arg harness "$harness" --arg sid "$sid" --arg agent "$opencode_mode" \
        --arg model "$meta_model" --arg by "$me" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
        {harness:$harness,route:"api",opencode_session_id:$sid,agent:$agent,
         model:$model,caller:$by,spawned_at:$at}')"
    name="$(CMUX_MUNICATE_TRUST_TARGET="opencode:$sid" municate_register_target "opencode:$sid" "$name" "$meta")"
    agent_opencode_has_live_tui "$target_dir" || tui_status=$?
    if [ "$tui_status" -eq 1 ]; then
        cmux new-workspace --name OpenCode --cwd "$target_dir" --focus false \
            --command "$(printf '%q --session %q' "$AGENT_OPENCODE_BIN_CACHE" "$sid")" >/dev/null ||
            echo "cmux-municate spawn: warning: could not open OpenCode workspace for $sid" >&2
    fi
    id=""
    result=0
    if [ "$task_set" -eq 1 ]; then
        id="$(send_first_task "opencode:$sid")" || result=$?
    elif [ "$no_say" -eq 0 ]; then
        municate_deliver_session "opencode:$sid" "${say:-You are '$name' on the cmux bus.}" || result=$?
    fi
    printf 'cmux-municate spawn: %s -> %s%s\n' "$name" "$sid" "${id:+ (event $id)}"
    return "$result"
}

opencode_dismiss() {
    local sid="${1#opencode:}" delete="$2"
    if [ "$delete" -eq 0 ]; then
        printf 'left OpenCode session %s open\n' "$sid"
    elif agent_opencode_api session.remove --param "sessionID=$sid" >/dev/null; then
        printf 'deleted OpenCode session %s\n' "$sid"
    else
        echo "cmux-municate dismiss: could not delete $sid; kept registration" >&2
        return 1
    fi
}
