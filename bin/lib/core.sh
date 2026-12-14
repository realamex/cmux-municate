#!/usr/bin/env bash
# Modified from 0xNekr/cmux-bus (Apache-2.0) by realamex, 2026.

CMUX_MUNICATE_CLI_DIR=""
CMUX_MUNICATE_CLI_CHANNEL=""
CMUX_MUNICATE_REMAINING_ARGS=()

municate_common_usage() {
    printf '%s\n' '  --channel SLUG     named channel (default: global)' \
                  '  --state-dir DIR    explicit state directory'
}

municate_parse_common() {
    CMUX_MUNICATE_CLI_DIR=""
    CMUX_MUNICATE_CLI_CHANNEL=""
    CMUX_MUNICATE_REMAINING_ARGS=()

    while [ $# -gt 0 ]; do
        case "$1" in
            --state-dir)
                [ $# -ge 2 ] || { echo "${AGENT_CMD}: --state-dir needs a directory" >&2; exit 2; }
                CMUX_MUNICATE_CLI_DIR="$2"
                shift 2
                ;;
            --state-dir=*)
                CMUX_MUNICATE_CLI_DIR="${1#--state-dir=}"
                shift
                ;;
            --channel|--channel=*)
                if [ "$1" = --channel ]; then
                    [ $# -ge 2 ] || exit 2
                    CMUX_MUNICATE_CLI_CHANNEL="$2"
                    shift
                else
                    CMUX_MUNICATE_CLI_CHANNEL="${1#*=}"
                fi
                [ -n "$CMUX_MUNICATE_CLI_CHANNEL" ] || { echo "${AGENT_CMD}: missing task bus slug" >&2; exit 2; }
                shift
                ;;
            --)
                shift
                while [ $# -gt 0 ]; do
                    CMUX_MUNICATE_REMAINING_ARGS+=("$1")
                    shift
                done
                break
                ;;
            *)
                CMUX_MUNICATE_REMAINING_ARGS+=("$1")
                shift
                ;;
        esac
    done
}

# Message commands need to preserve the separator and literal body after the target.
municate_parse_message_options() {
    local common=()
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --state-dir|--channel) [ "$#" -ge 2 ] || return 2; common+=("$1" "$2"); shift 2;;
            --state-dir=*|--channel=*) common+=("$1"); shift;;
            --) shift; break;;
            *) break;;
        esac
    done
    municate_parse_common ${common[@]+"${common[@]}"}
    CMUX_MUNICATE_MESSAGE_OPTIONS=(${common[@]+"${common[@]}"})
    CMUX_MUNICATE_REMAINING_ARGS=("$@")
}

municate_state_home() {
    if [ -n "${XDG_STATE_HOME:-}" ]; then
        printf '%s\n' "$XDG_STATE_HOME"
    else
        printf '%s\n' "$HOME/.local/state"
    fi
}

municate_root() {
    printf '%s/cmux-municate\n' "$(municate_state_home)"
}

municate_resolve_dir() {
    local dir channel root
    root="$(municate_root)"
    dir="${CMUX_MUNICATE_CLI_DIR:-}"
    channel="${CMUX_MUNICATE_CLI_CHANNEL:-}"
    if [ -z "$dir$channel" ]; then
        dir="${CMUX_MUNICATE_STATE_DIR:-}"
        channel="${CMUX_MUNICATE_CHANNEL:-}"
    fi
    if [ -n "$dir" ]; then
        case "$dir" in /*) printf '%s\n' "$dir";; *) printf '%s/%s\n' "$PWD" "$dir";; esac
    elif [ -n "$channel" ]; then
        if ! [[ "$channel" =~ ^[a-zA-Z0-9._-]+$ ]] || [ "$channel" = . ] || [ "$channel" = .. ]; then
            echo "$AGENT_CMD: invalid channel '$channel'" >&2
            return 2
        fi
        if [ "$channel" = default ]; then printf '%s/default\n' "$root"; else printf '%s/channels/%s\n' "$root" "$channel"; fi
    elif [ -n "${OPENCODE_SESSION_ID:-}" ] && dir="$(municate_opencode_context_dir "$OPENCODE_SESSION_ID")"; then
        printf '%s\n' "$dir"
    else
        printf '%s/default\n' "$root"
    fi
}

# Canonical channel paths keep the same doorbell form across subprocesses.
municate_frame_suffix() {
    local root
    root="$(municate_root)"
    if [ "$CMUX_MUNICATE_EXPLICIT_DIR" -eq 1 ]; then
        printf 'state-dir=%q' "$CMUX_MUNICATE_DIR"
        return
    fi
    case "$CMUX_MUNICATE_DIR" in
        "$root/default") [ -z "${1:-}" ] || printf '%s' 'channel=default';;
        "$root/channels/"*)
            local slug="${CMUX_MUNICATE_DIR#"$root/channels/"}"
            if [[ "$slug" =~ ^[a-zA-Z0-9._-]+$ ]]; then printf 'channel=%s' "$slug"; else printf 'state-dir=%q' "$CMUX_MUNICATE_DIR"; fi;;
        *) printf 'state-dir=%q' "$CMUX_MUNICATE_DIR";;
    esac
}

municate_set_paths() {
    CMUX_MUNICATE_DIR="$(municate_resolve_dir)" || return $?
    CMUX_MUNICATE_EXPLICIT_DIR=0
    if [ -n "$CMUX_MUNICATE_CLI_DIR" ] || { [ -z "$CMUX_MUNICATE_CLI_CHANNEL" ] && [ -n "${CMUX_MUNICATE_STATE_DIR:-}" ]; }; then
        CMUX_MUNICATE_EXPLICIT_DIR=1
    fi
    CMUX_MUNICATE_FILE="$CMUX_MUNICATE_DIR/bus.jsonl"
    CMUX_MUNICATE_LOCK="$CMUX_MUNICATE_DIR/bus.lock"
    CMUX_MUNICATE_SESSIONS_FILE="$CMUX_MUNICATE_DIR/sessions.json"
    CMUX_MUNICATE_ARCHIVE_FILE="$CMUX_MUNICATE_DIR/archived.json"
}

municate_forward_options() {
    local suffix
    suffix="$(municate_frame_suffix 1)" || return 1
    case "$suffix" in
        channel=*) CMUX_MUNICATE_FORWARD=(--channel "${suffix#channel=}");;
        *) CMUX_MUNICATE_FORWARD=(--state-dir "$CMUX_MUNICATE_DIR");;
    esac
}

municate_need_existing() {
    [ -d "$CMUX_MUNICATE_DIR" ] && [ -f "$CMUX_MUNICATE_FILE" ] || {
        echo "${AGENT_CMD}: no bus at $CMUX_MUNICATE_DIR — run 'cmux-municate init <your_name>' first" >&2
        exit 1
    }
}

municate_need_sessions() {
    [ -f "$CMUX_MUNICATE_SESSIONS_FILE" ] || {
        echo "${AGENT_CMD}: no sessions registry at $CMUX_MUNICATE_SESSIONS_FILE — run 'cmux-municate init <your_name>' first" >&2
        exit 1
    }
}

# Call under registry.lock: an existing event log without its registry is not
# an empty bus and cannot safely be initialized in place.
municate_initialize_registry() {
    if [ ! -s "$CMUX_MUNICATE_SESSIONS_FILE" ]; then
        if [ -s "$CMUX_MUNICATE_FILE" ]; then
            echo "${AGENT_CMD}: event log has no sessions registry at $CMUX_MUNICATE_DIR; use a clean bus" >&2
            return 1
        fi
        printf '{"sessions":{},"meta":{}}\n' > "$CMUX_MUNICATE_SESSIONS_FILE" || return 1
    fi
    [ -e "$CMUX_MUNICATE_FILE" ] || touch "$CMUX_MUNICATE_FILE"
}

municate_cmux_tree() {
    cmux rpc system.tree '{"all":true}' | jq -ce 'select((.windows | type) == "array")'
}

municate_is_opencode_target() {
    [[ "$1" == opencode:* ]]
}

municate_receipt() {
    local action="$1" recipient="$2" id="$3" address="$4" suffix="${5:-}"
    if municate_is_opencode_target "$address"; then
        suffix="$suffix [$address]"
    fi
    printf '%s -> %s (%s)%s\n' "$action" "$recipient" "$id" "$suffix" >&2
}

# 0: live, 1: confirmed missing/archived, 2: unknown.
municate_is_session_live() {
    local target="$1" surfaces="${2:-}"
    [ -n "$target" ] || return 1
    if municate_is_opencode_target "$target"; then
        municate_opencode_session_alive "${target#opencode:}"
    else
        [ -z "$surfaces" ] || grep -qxF -- "$target" <<< "$surfaces"
    fi
}

municate_frame_header() {
    jq -r --arg bus "${2:-}" '
        .type as $type |
        "[cmux-municate \($type) · \(.from) · \(.id)" +
        (if (.ref // "") != "" and (.type | IN("send","ask","block")) then " ref=\(.ref)" else "" end) +
        (if $bus != "" then " \($bus)" else "" end) + "]"
    ' <<< "$1"
}

municate_external_body() (
    local event="$1" size="$2" id dir file tmp summary
    id="$(jq -er '.id | select(test("^[A-Za-z0-9]+$"))' <<< "$event")" || return 1
    dir="$(cd "$CMUX_MUNICATE_DIR" && pwd -P)/messages" || return 1
    mkdir -p "$dir" || return 1
    file="$dir/$id.md"
    tmp="$(mktemp "$dir/.$id.XXXXXX")" || return 1
    trap 'rm -f "$tmp"' EXIT
    jq -j '.body' <<< "$event" > "$tmp" && mv -f "$tmp" "$file" || return 1
    summary="$(jq -r '
        def trim: sub("^ +"; "") | sub(" +$"; "");
        [limit(2; .body | split("\n")[]
            | gsub("[\\p{Z}\\t]+"; " ") | gsub("\\p{Cc}"; "") | trim
            | sub("^(?:#{1,6}(?: +|$)|[-+*] +|> *|[0-9]+[.)] +)+"; "")
            | select(test("^(?:-{3,}$|={3,}$|`{3,}|~{3,})") | not)
            | gsub("\\*\\*|__|`"; "") | gsub(" +"; " ") | trim
            | select(length > 0))]
        | if length == 0 then ""
          elif length == 2 and (.[0] | length) <= 12 then join("：")
          else .[0] end
        | if length > 50 then .[:50] + "…" else . end
    ' <<< "$event")" || return 1
    if [ -n "$summary" ]; then
        printf '%s\n' "$summary"
    fi
    printf '完整正文(%sB): %s\n' "$size" "$file"
)

municate_cmux_doorbell() {
    local event="$1" bus="${2:-}" header size suffix
    header="$(municate_frame_header "$event" "$bus")" || return 1
    size="$(jq '.body | utf8bytelength' <<< "$event")" || return 1
    suffix="$(jq -jr '.body | sub("(\\r?\\n)+$"; "") | select(utf8bytelength <= 200 and all(explode[]; . == 9 or (. >= 32 and . != 127)))' <<< "$event")" || return 1
    if [ "$size" -gt 0 ] && [ -z "$suffix" ]; then
        suffix="$(municate_external_body "$event" "$size")" || return 1
    fi
    printf '%s%s\n' "$header" "${suffix:+$'\n'$suffix}"
}

municate_prepare_body() {
    local file="$1" body="$2" source="body file"
    if [ -z "$file" ]; then
        CMUX_MUNICATE_BODY_ARGS=(--arg body "$body")
        return
    fi
    if [ "$file" = - ]; then
        source="body from stdin"
        CMUX_MUNICATE_BODY_TEMP="$(mktemp)" || return 1
        trap 'rm -f "$CMUX_MUNICATE_BODY_TEMP"' EXIT
        cat > "$CMUX_MUNICATE_BODY_TEMP" || return 1
        file="$CMUX_MUNICATE_BODY_TEMP"
    fi
    [ -f "$file" ] && [ -r "$file" ] || { echo "${AGENT_CMD}: unreadable body file: $file" >&2; return 2; }
    if ! jq -Rse 'test("\\S")' "$file" >/dev/null; then
        echo "${AGENT_CMD}: empty $source" >&2
        return 2
    fi
    CMUX_MUNICATE_BODY_ARGS=(--rawfile body "$file")
}
municate_mtime() {
    local stamp
    # GNU stat may print filesystem data before rejecting BSD's -f %m form.
    # Capture each attempt separately so failed output cannot enter arithmetic.
    if stamp="$(stat -f %m "$1" 2>/dev/null)" || stamp="$(stat -c %Y "$1" 2>/dev/null)"; then
        case "$stamp" in ''|*[!0-9]*) return 0;; esac
        printf '%s\n' "$stamp"
    fi
    return 0
}

# Stable-ish host id so we only trust `kill -0` for a holder on the same host.
municate_hostid() {
    printf '%s' "${HOSTNAME:-$(hostname 2>/dev/null || echo unknown)}"
}

# Shared jq definitions for thread traversal and outstanding asks. The reducer
# only closes asks already seen in the log, including legacy root-level answers.
MUNICATE_JQ_THREADS='
    def events: split("\n") | map(fromjson? | objects | select(.id));
    def event_index: map({key:.id,value:.}) | from_entries;
    def root_walk($m;$e;$path):
        ($path | index($e.id)) as $cycle |
        if $cycle != null then ($path[$cycle:] | min)
        elif $e.ref == null or $m[$e.ref] == null then $e.id
        else root_walk($m;$m[$e.ref];$path + [$e.id]) end;
    def root($m;$e): root_walk($m;$e;[]);
    def open_asks($m):
        reduce .[] as $e ({};
            if $e.type == "ask" and $e.status == "open" then
                .[$e.id] = {root:root($m;$e),last:$e}
            elif $e.type == "answer" and $e.ref != null then
                $m[$e.ref] as $parent |
                if $parent.type == "ask" then del(.[$e.ref])
                elif $parent != null and root($m;$parent) == $e.ref then
                    with_entries(select(.value.root != $e.ref or .value.last.to != $e.from))
                else . end
            else . end);
'

municate_append_event() (

    local event="$1"

    case "$event" in
        *$'\n'*|*$'\r'*)
            echo "${AGENT_CMD}: refusing to append event with raw newline/control characters" >&2
            exit 1
            ;;
    esac

    printf '%s\n' "$event" | jq -e '
        type == "object"
        and (.id | type == "string")
        and (.ts | type == "string")
        and (.from | type == "string")
        and (.to | type == "string")
        and (.type | IN("send","ask","answer","block"))
        and ((.ref == null) or (.ref | type == "string"))
        and (.status | IN("open","done","blocked"))
        and ((.cwd == null) or (.cwd | type == "string"))
        and (.body | type == "string")
    ' >/dev/null || {
        echo "${AGENT_CMD}: generated event does not match the bus schema" >&2
        exit 1
    }

    AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
    agent_operation_lock "$CMUX_MUNICATE_LOCK" || exit 1

    if [ "${2:-}" = check-hops ]; then
        local ref limit="${CMUX_MUNICATE_MAX_HOPS:-10}" hops
        ref="$(printf '%s\n' "$event" | jq -r 'select(.to != "user" or .type != "block") | .ref // empty')"
        if [ -n "$ref" ]; then
            [[ "$limit" =~ ^[0-9]+$ ]] || { echo "${AGENT_CMD}: invalid CMUX_MUNICATE_MAX_HOPS" >&2; exit 2; }
            hops="$(jq -Rsr --arg ref "$ref" '
                reduce (split("\n")[] | fromjson? | select(type == "object" and .id)) as $e
                    ({roots:{}, hops:{}};
                     ($e.ref as $parent | .roots[$parent // ""] // $e.id) as $root |
                     .roots[$e.id] = $root |
                     if $e.ref then .hops[$root] += 1 else . end) |
                .hops[.roots[$ref] // ""] // 0
            ' "$CMUX_MUNICATE_FILE")" || exit 1
            if [ "$hops" -ge "$limit" ]; then
                echo "${AGENT_CMD}: thread reached $limit hops; escalate with 'cmux-municate send user block --ref $ref ...'" >&2
                exit 1
            fi
        fi
    fi
    if [ "${2:-}" = dedupe-answer ]; then
        local duplicate from ref
        read -r from ref < <(jq -r '[.from,.ref] | @tsv' <<< "$event") || exit 1
        duplicate="$(jq -Rsc --arg from "$from" --arg ref "$ref" '
            reduce (split("\n")[] | fromjson? | objects |
                select(.type == "answer" and .from == $from and .ref == $ref)) as $answer
                (null; $answer) | select(. != null)
        ' "$CMUX_MUNICATE_FILE")" || exit 1
        if [ -n "$duplicate" ]; then
            printf '%s\n' "$duplicate"
            exit 0
        fi
    fi
    printf '%s\n' "$event" >> "$CMUX_MUNICATE_FILE" || exit 1
)

municate_current_session() {
    local surface="${CMUX_SURFACE_ID:-}" workspace="${CMUX_WORKSPACE_ID:-}" ref="" location entries name sid driver harness
    local first="" matched="" bound=0
    local mismatched=() names
    [ -f "$CMUX_MUNICATE_SESSIONS_FILE" ] || return 0
    if [ -n "${OPENCODE_SESSION_ID:-}" ]; then
        name="$(municate_name_by_address "opencode:$OPENCODE_SESSION_ID")" || return 1
        if [ -n "$name" ]; then printf '%s\n' "$name"; return; fi
    fi
    [ -n "$surface" ] || return 0
    if [[ "$surface" == surface:* ]]; then
        ref="$surface"
        if location="$(municate_cmux_terminal "$surface" 2>/dev/null)"; then
            surface="$(jq -r '.id' <<< "$location")" || return 1
            workspace="$(jq -r '.workspace_id' <<< "$location")" || return 1
        fi
    fi
    # Older registrations can store a surface reference rather than its UUID.
    if [ -z "$ref" ] && jq -e '. as $r | any(.sessions | to_entries[];
        (.value | startswith("surface:")) and (($r.meta[.key].session_id // "") != ""))' "$CMUX_MUNICATE_SESSIONS_FILE" >/dev/null &&
        location="$(municate_cmux_terminal "$surface" 2>/dev/null)"; then
        ref="$(jq -r '.ref // empty' <<< "$location")" || return 1
    fi
    entries="$(jq -c --arg s "$surface" --arg ref "$ref" '. as $r | .sessions | to_entries[] |
        select(.value == $s or ($ref != "" and .value == $ref)) | {name:.key,meta:$r.meta[.key]}' "$CMUX_MUNICATE_SESSIONS_FILE")" || return 1
    while IFS= read -r location; do
        [ -n "$location" ] || continue
        name="$(jq -r '.name' <<< "$location")" || return 1
        first="${first:-$name}"
        sid="$(jq -r '.meta.session_id // empty' <<< "$location")" || return 1
        [ -n "$sid" ] || continue
        bound=1
        driver="$(jq -r '.meta.session_driver // empty' <<< "$location")" || return 1
        if [ -z "$driver" ]; then
            harness="$(jq -r '.meta.harness // empty' <<< "$location")" || return 1
            driver="$(municate_pane_driver "$harness" "$workspace" "$surface")" || return 1
        fi
        if [ "$(municate_pane_session_id "$driver" "$workspace" "$surface")" != "$sid" ]; then
            mismatched+=("$name")
            continue
        fi
        if [ -n "$matched" ]; then
            echo "$AGENT_CMD: source pane matches multiple registered sessions; blocked" >&2
            return 1
        fi
        matched="$name"
    done <<< "$entries"
    if [ "$bound" -eq 1 ] && [ -z "$matched" ]; then
        names="$(IFS=,; printf '%s' "${mismatched[*]}")"
        name='<name>'
        [ "${#mismatched[@]}" -ne 1 ] || name="${mismatched[0]}"
        echo "$AGENT_CMD: source session identity does not match its registration ($names); blocked — run 'cmux-municate init --rebind $name' to rebind" >&2
        return 1
    fi
    printf '%s\n' "${matched:-$first}"
}

municate_context_lock_path() {
    local sid="${1#opencode:}"
    printf '%s/%s.context.lock\n' "$CMUX_MUNICATE_DIR" "${sid//[^a-zA-Z0-9_-]/_}"
}

municate_wait_for_registration() (
    local name="$1" address="$2" lock
    lock="$(municate_context_lock_path "$address")"
    if [ -d "$lock" ]; then
        AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
        agent_operation_lock "$lock" || return 1
    fi
    if ! jq -e --arg n "$name" --arg a "$address" '.sessions[$n] == $a' "$CMUX_MUNICATE_SESSIONS_FILE" >/dev/null; then
        echo "${AGENT_CMD}: registration changed for '$name'; retry sending" >&2
        return 1
    fi
)

# Called with the address lock held, after publishing the registry row.
municate_finish_registration() {
    local address="$1" name="$2" before="$3" after="$4" previous="${5:-}" saved="${6:-null}" aliases="${7:-}"
    [ -n "$aliases" ] || aliases='{}'
    municate_put_opencode_context "$address" "$name" && return 0
    echo "${AGENT_CMD}: failed to write context for $address" >&2
    agent_registry_update --arg n "$name" --arg previous "$previous" --argjson saved "$saved" --argjson before "$before" --argjson after "$after" --argjson aliases "$aliases" '
        if [.sessions[$n], .meta[$n]] != $after then .
        else
            (if $before[0] == null then del(.sessions[$n]) else .sessions[$n] = $before[0] end) |
            (if $before[1] == null then del(.meta[$n]) else .meta[$n] = $before[1] end) |
            reduce (($aliases + (if $previous == "" then {} else {($previous):$saved} end)) | to_entries[]) as $alias (. ;
                if .sessions | has($alias.key) then . else
                    .sessions[$alias.key] = $alias.value[0] |
                    if $alias.value[1] == null then . else .meta[$alias.key] = $alias.value[1] end
                end)
        end
    ' || echo "${AGENT_CMD}: failed to roll back registry row for $address" >&2
    return 1
}

# Keep registry locks and traps local to these operations (spawn can hold its own lock).
municate_ensure_caller() (

    local name address title tmp before after binding='{}' context_lock="" wrote=0
    name="$(municate_current_session)" || exit 1
    if [ -n "${OPENCODE_SESSION_ID:-}" ]; then
        address="opencode:$OPENCODE_SESSION_ID"
        context_lock="$(municate_context_lock_path "$address")"
    else
        address="${CMUX_SURFACE_ID:-}"
    fi
    # A registered pane is not the identity of an unregistered OpenCode tab.
    if [ -n "$name" ] && { [ -z "$context_lock" ] || [ ! -d "$context_lock" ]; } &&
        { [ -z "$context_lock" ] ||
          jq -e --arg n "$name" --arg a "$address" '.sessions[$n] == $a' "$CMUX_MUNICATE_SESSIONS_FILE" >/dev/null; }; then
        municate_need_existing
        printf '%s\n' "$name"
        exit 0
    fi
    [ -n "$address" ] || {
        echo "${AGENT_CMD}: caller is not registered; automatic registration requires a session or pane identity" >&2
        exit 1
    }
    mkdir -p "$CMUX_MUNICATE_DIR" || exit 1
    AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
    if [ -n "$context_lock" ]; then
        agent_operation_lock "$context_lock" || exit 1
    fi
    name=""
    if [ -s "$CMUX_MUNICATE_SESSIONS_FILE" ]; then
        name="$(municate_name_by_address "$address")" || exit 1
    fi
    title=""
    if [ -z "$name" ]; then
        if [ -n "$context_lock" ]; then
            title="$(municate_opencode_session_alive "${address#opencode:}" title 2>/dev/null || true)"
        else
            title="$(municate_cmux_terminal "$address" 2>/dev/null | jq -r '.workspace_title | strings' || true)"
        fi
    fi
    agent_operation_lock "$CMUX_MUNICATE_DIR/registry.lock" || exit 1

    municate_initialize_registry || exit 1
    if [ -n "$context_lock" ]; then
        name="$(municate_name_by_address "$address")" || exit 1
    else
        name="$(municate_current_session)" || exit 1
    fi
    if [ -z "$name" ]; then
        name="$(municate_registration_name "$address" "$title")" || exit 1
        before="$(jq -c --arg n "$name" '[.sessions[$n], .meta[$n]]' "$CMUX_MUNICATE_SESSIONS_FILE")" || exit 1
        tmp="$(mktemp "$CMUX_MUNICATE_SESSIONS_FILE.tmp.XXXXXX")" || exit 1
        if [ -z "$context_lock" ]; then
            binding="$(municate_initial_pane_binding "" "${CMUX_WORKSPACE_ID:-}" "$address")" || exit 1
        fi
        if ! jq --arg n "$name" --arg a "$address" --argjson now "$(date +%s)" --argjson binding "$binding" '
            .sessions[$n] = $a |
             .meta[$n] = ({registered_at:$now} + (if $a | startswith("opencode:") then {harness:"opencode",route:"api",self:true} else $binding end))
        ' "$CMUX_MUNICATE_SESSIONS_FILE" > "$tmp" ||
            ! after="$(jq -c --arg n "$name" '[.sessions[$n], .meta[$n]]' "$tmp")" ||
            ! mv "$tmp" "$CMUX_MUNICATE_SESSIONS_FILE"; then
            rm -f "$tmp"
            exit 1
        fi
        wrote=1
    fi
    agent_operation_unlock "$CMUX_MUNICATE_DIR/registry.lock"
    if [ "$wrote" -eq 1 ] && [ -n "$context_lock" ]; then
        municate_finish_registration "$address" "$name" "$before" "$after" || exit 1
    fi
    printf '%s\n' "$name"
)

municate_registration_name() {
    local address="$1" title="$2" fallback=cmux base
    if municate_is_opencode_target "$address"; then
        fallback=opencode
    fi
    base="$(jq -nr --arg title "$title" --arg fallback "$fallback" '
        ($title | ascii_downcase) as $lower |
        if $fallback == "opencode" and ($lower | test("^\\s*new session\\b")) then $fallback
        else $lower | gsub("[^a-z0-9_-]+"; "-") | sub("^[^a-z]*"; "") | .[:24] | sub("-+$"; "") |
            if length == 0 then $fallback else . end
        end
    ')" || return 1
    municate_available_name "$base"
}

municate_available_name() {
    jq -r --arg base "$1" '
        # A truncated base can already end in one of the generated suffixes.
        .sessions as $sessions | first(range(0; ($sessions | length) + 2) |
        (if . == 0 then $base else
            ("-" + tostring) as $suffix | ($base[:(24 - ($suffix | length))] | sub("-+$"; "")) + $suffix
        end) | select($sessions[.] == null))
    ' "$CMUX_MUNICATE_SESSIONS_FILE"
}

# Call with registry.lock held; a spawn reserves its name until registration.
municate_collision_name() {
    local base="$1" self="${2:-}" candidate="$1" occupied hash attempt
    for ((attempt=0; attempt<=65536; attempt++)); do
        occupied="$(jq -r --arg n "$candidate" '.sessions[$n] // empty' "$CMUX_MUNICATE_SESSIONS_FILE")" || return 1
        if [ -n "$self" ] && [ "$occupied" = "$self" ]; then
            printf '%s\n' "$candidate"
            return
        fi
        if [ -z "$occupied" ] && [ ! -d "$CMUX_MUNICATE_DIR/$candidate.spawn.lock" ]; then
            printf '%s\n' "$candidate"
            return
        fi
        hash="$(printf '%s:%s:%s' "$(date +%s)" "$$" "$attempt" | shasum -a 256)" || return 1
        candidate="${base:0:27}-${hash:0:4}"
    done
    echo "$AGENT_CMD: could not allocate a name for '$base'" >&2
    return 1
}

municate_name_by_address() {
    jq -r --arg address "$1" --arg alt "${2:-}" '
        first(.sessions | to_entries[] | select(.value == $address or .value == $alt) | .key) // empty
    ' "$CMUX_MUNICATE_SESSIONS_FILE"
}

municate_cmux_terminal() {
    municate_cmux_tree | jq -ce --arg address "$1" '
        first(.windows[].workspaces[] as $workspace | $workspace.panes[] as $pane | $pane.surfaces[] |
            select(.type == "terminal" and ((.id | ascii_downcase) == ($address | ascii_downcase) or .ref == $address)) |
            . + {workspace_id:$workspace.id, workspace_title: (if $pane.dock_scope == null then $workspace.title else null end)}) // empty
    '
}

municate_uuid_pattern='[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}'

municate_cmux_catalog() {
    cmux rpc surface.catalog | jq -ce 'select(.projections | type == "array")'
}

# Normalize both stable-ID sources to a unique typed runtime address.
municate_stable_address() {
    jq -r --arg kind "$1" --arg id "$2" --arg source "$3" '
        def matches: type == "string" and ascii_downcase == ($id | ascii_downcase);
        def mappings:
            if $source == "catalog" then .projections[] |
                (["surface",.stable_surface_id,.surface_id], ["workspace",.stable_workspace_id,.workspace_id])
            else .windows[] |
                ((.tabManager.workspaces[]? | ["workspace",.stableId,.workspaceId]),
                 ((.tabManager.workspaces[]?.panels[]?, .dock.panels[]?) | ["surface",.stableSurfaceId,.id]))
            end;
        [mappings | select(($kind == "any" or .[0] == $kind) and (.[1] | matches)) |
            [.[0], (.[2] | ascii_downcase)]] | unique |
        if any(.[][0]; . == "surface") then map(select(.[0] == "surface")) else . end |
        if length > 1 then error("ambiguous stable ID " + $id) else .[] | @tsv end'
}

# A live match with no terminal is final, not a miss eligible for fallback.
municate_live_address() {
    jq -c --arg kind "$1" --arg id "$2" --arg mode "$3" '
        def matches($type): ($kind == "any" or $kind == $type) and
            (((.id // "") | ascii_downcase) == ($id | ascii_downcase) or .ref == $id);
        def workspaces: .windows[].workspaces[];
        def panes: workspaces | .panes[];
        def terminals: map(select(.type == "terminal")) | unique_by(.id);
        first(panes | .surfaces[] | select(matches("surface")) | {kind:"surface",items:([.] | terminals)}) //
        first(workspaces | select(matches("workspace")) |
            {kind:"workspace",items:(if $mode == "workspace" then [.] else [.panes[].surfaces[]] | terminals end)}) //
        first(panes | select(matches("pane")) | {kind:"pane",items:(.surfaces | terminals)}) // empty'
}

municate_resolve_address() {
    local target="$1" kind="$2" mode="$3" id="$1" stable="" pattern tree result catalog mapping="" snapshot
    snapshot="$HOME/Library/Application Support/cmux/session-com.cmuxterm.app.json"
    pattern="^cmux://(workspace|surface)/($municate_uuid_pattern)([?].*)?$"
    if [[ "$target" =~ $pattern ]]; then
        kind="${BASH_REMATCH[1]}" id="${BASH_REMATCH[2]}"
        pattern="[?&]stable_${kind}_id=($municate_uuid_pattern)(&|$)"
        if [[ "$target" =~ $pattern ]]; then stable="${BASH_REMATCH[1]}"; fi
    elif [[ "$target" =~ ^(workspace|surface|pane)_id=($municate_uuid_pattern)$ ]]; then
        kind="${BASH_REMATCH[1]}" id="${BASH_REMATCH[2]}"
    elif [[ "$target" =~ ^(workspace|surface|pane):[0-9]+$ ]]; then
        kind="${target%%:*}"
    elif ! [[ "$target" =~ ^$municate_uuid_pattern$ ]]; then
        echo "$AGENT_CMD: invalid cmux address '$target'" >&2; return 2
    fi
    if [ "$mode" = workspace ] && [ "$kind" != workspace ]; then return 2; fi
    tree="$(municate_cmux_tree)" || { echo "$AGENT_CMD: cannot obtain live cmux tree" >&2; return 2; }
    result="$(municate_live_address "$kind" "$id" "$mode" <<< "$tree")" || return 2
    if [ -z "$result" ] && [ "$kind" != pane ] && [[ "$id" != *:* ]]; then
        stable="${stable:-$id}"
        if catalog="$(municate_cmux_catalog 2>/dev/null)"; then
            mapping="$(municate_stable_address "$kind" "$stable" catalog <<< "$catalog")" || return 2
        fi
        if [ -z "$mapping" ] && [ -r "$snapshot" ]; then
            mapping="$(municate_stable_address "$kind" "$stable" snapshot < "$snapshot")" || return 2
        fi
        if [ -n "$mapping" ]; then
            read -r kind id <<< "$mapping"
            [[ "$id" =~ ^$municate_uuid_pattern$ ]] || { echo "$AGENT_CMD: invalid runtime ID for '$target'" >&2; return 2; }
            tree="$(municate_cmux_tree)" || { echo "$AGENT_CMD: cannot recheck live cmux tree" >&2; return 2; }
            result="$(municate_live_address "$kind" "$id" "$mode" <<< "$tree")" || return 2
        fi
    fi
    if [ -z "$result" ]; then
        echo "$AGENT_CMD: '$target' not found in live surfaces/workspaces/panes or stable ID mappings" >&2
        return 2
    fi
    case "$(jq '.items | length' <<< "$result")" in
        1) jq -ce '.items[0]' <<< "$result";;
        0) echo "$AGENT_CMD: no live terminal in $(jq -r '.kind' <<< "$result") $target" >&2; return 2;;
        *) echo "$AGENT_CMD: multiple live terminals in $target; candidates:" >&2
           jq -r --slurpfile registry "${CMUX_MUNICATE_SESSIONS_FILE:-/dev/null}" '
               .items[] as $s | [($registry[0].sessions // {}) | to_entries[] |
                   select((.value | ascii_downcase) == ($s.id | ascii_downcase) or .value == $s.ref) | .key] |
               "  " + $s.id + (if length > 0 then " (" + join(", ") + ")" else "" end)' <<< "$result" >&2
           return 2;;
    esac
}

municate_resolve_workspace() {
    municate_resolve_address "$1" workspace "${2:-workspace}"
}

# 1 means a registry name; 2 means a direct address that could not be resolved.
municate_parse_target() {
    local target="$1" terminal
    if [[ "$target" =~ ^opencode:ses_[A-Za-z0-9]+$ ]]; then
        printf '%s\n' "$target"
    elif [[ "$target" =~ ^ses_[A-Za-z0-9]{8,}$ ]]; then
        printf 'opencode:%s\n' "$target"
    elif [[ "$target" == opencode:* ]]; then
        echo "$AGENT_CMD: invalid OpenCode address '$target'" >&2; return 2
    elif [[ "$target" =~ ^$municate_uuid_pattern$ || "$target" =~ ^(cmux://|(surface|workspace|pane)(:|_id=)) ]]; then
        terminal="$(municate_resolve_address "$target" any terminal)" || return 2
        jq -er '.id' <<< "$terminal" || return 2
    else
        return 1
    fi
}

municate_register_target() (
    local address="$1" alias="${2:-}" meta="${3:-null}"
    local alternate="" name surface title="" tmp before after wrote=0 previous="" saved=null binding harness
    AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
    if municate_is_opencode_target "$address"; then
        agent_operation_lock "$(municate_context_lock_path "$address")" || exit 1
        if [ -z "$alias" ] || [ "${CMUX_MUNICATE_TRUST_TARGET:-}" != "$address" ]; then
            title="$(municate_opencode_session_alive "${address#opencode:}" title)" || {
                echo "${AGENT_CMD}: OpenCode target $address is not reachable" >&2
                exit 1
            }
        fi
    else
        surface="$(municate_cmux_terminal "$address")" || { echo "${AGENT_CMD}: no live terminal for $address" >&2; exit 1; }
        address="$(jq -er '.id' <<< "$surface")" || exit 1
        alternate="$(jq -r '.ref // empty' <<< "$surface")" || exit 1
        title="$(jq -r '.workspace_title | strings' <<< "$surface")" || exit 1
    fi
    agent_operation_lock "$CMUX_MUNICATE_DIR/registry.lock" || exit 1

    if [ -n "$alias" ] || municate_is_opencode_target "$address"; then
        name="$(municate_name_by_address "$address" "$alternate")" || exit 1
    else
        name="$(OPENCODE_SESSION_ID= CMUX_SURFACE_ID="$address" CMUX_WORKSPACE_ID="$(jq -r '.workspace_id' <<< "$surface")" \
            municate_current_session)" || exit 1
        if [ -z "$name" ] && [ -n "$alternate" ]; then
            name="$(municate_name_by_address "$address" "$alternate")" || exit 1
        fi
    fi
    if [ -n "$name" ] && [ -n "$alias" ] && [ "$alias" != "$name" ] &&
        [ "${CMUX_MUNICATE_REGISTER_SELF:-0}" -eq 1 ]; then
        previous="$name"
        saved="$(jq -c --arg n "$previous" '[.sessions[$n], .meta[$n]]' "$CMUX_MUNICATE_SESSIONS_FILE")" || exit 1
        name=""
    fi
    if [ -z "$name" ]; then
        name="$alias"
        if [ -z "$name" ]; then
            name="$(municate_registration_name "$address" "$title")" || exit 1
        else
            if [ "${CMUX_MUNICATE_RESERVED_NAME:-}" != "$name" ]; then
                name="$(municate_collision_name "$name" "$address")" || exit 1
            fi
        fi
        if [ "$name" = "$previous" ]; then printf '%s\n' "$name"; exit 0; fi
        if municate_is_opencode_target "$address"; then
            before="$(jq -c --arg n "$name" '[.sessions[$n], .meta[$n]]' "$CMUX_MUNICATE_SESSIONS_FILE")" || exit 1
        fi
        if ! municate_is_opencode_target "$address"; then
            harness="$(jq -r '.harness // empty' <<< "$meta")" || exit 1
            binding="$(municate_initial_pane_binding "$harness" "$(jq -r '.workspace_id' <<< "$surface")" "$address")" || exit 1
            meta="$(jq -nc --argjson binding "$binding" --argjson meta "$meta" '$binding + ($meta // {})')" || exit 1
        fi
        tmp="$(mktemp "$CMUX_MUNICATE_SESSIONS_FILE.tmp.XXXXXX")" || exit 1
        if ! jq --arg n "$name" --arg a "$address" --arg previous "$previous" --argjson meta "$meta" --argjson now "$(date +%s)" '
            (if $previous == "" then . else del(.sessions[$previous], .meta[$previous]) end) |
            .sessions[$n] = $a | .meta[$n] = (($meta // {}) + {registered_at:$now})
        ' "$CMUX_MUNICATE_SESSIONS_FILE" > "$tmp"; then
            rm -f "$tmp"
            exit 1
        fi
        if municate_is_opencode_target "$address"; then
            after="$(jq -c --arg n "$name" '[.sessions[$n], .meta[$n]]' "$tmp")" || { rm -f "$tmp"; exit 1; }
        fi
        mv "$tmp" "$CMUX_MUNICATE_SESSIONS_FILE" || { rm -f "$tmp"; exit 1; }
        wrote=1
    fi
    agent_operation_unlock "$CMUX_MUNICATE_DIR/registry.lock"
    if [ "$wrote" -eq 1 ] && municate_is_opencode_target "$address"; then
        municate_finish_registration "$address" "$name" "$before" "$after" "$previous" "$saved" || exit 1
    fi
    printf '%s\n' "$name"
)

# ---- Configuration ----
agent_config_file() {
    printf '%s\n' "${CMUX_MUNICATE_CONFIG_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/cmux-municate/config.json}"
}

agent_config_builtin() {
    # model_style: "flag" -> "<launch> <model_flag> <model>" (claude, codex);
    #              "opencode" -> "OPENCODE_CONFIG_CONTENT='{\"model\":\"<model>\"}' <launch>"
    #              because the opencode TUI has no --model flag (only `opencode run`
    #              does); the model must come from config, which OPENCODE_CONFIG_CONTENT
    #              injects inline at local precedence.
    # opencode default_model is empty: with no --model, opencode keeps its own
    # configured default; --model then overrides it via the inline config.
    cat <<'JSON'
{
  "default_role": "exec",
  "roles": {
    "exec": {"default_harness":"opencode"},
    "plan": {"default_harness":"opencode"}
  },
  "harness_info": {
    "opencode": {"driver":"opencode","route":"api","launch":"opencode","spawn_cwd":"~"},
    "agy": {"driver":"agy","route":"cmux","launch":"agy","placement":"workspace","model_style":"flag","model_flag":"--model","effort_flag":"--effort","mode_flag":"--mode","initial_prompt_style":"flag:-i","ready_timeout":25},
    "grok": {"driver":"grok","route":"cmux","launch":"grok","placement":"workspace","model_style":"flag","model_flag":"--model","effort_flag":"--reasoning-effort","mode_flag":"--permission-mode","initial_prompt_style":"positional","ready_timeout":25},
    "opencode-pane": {"driver":"generic","route":"cmux","launch":"opencode","placement":"tab","model_style":"opencode","initial_prompt_style":"paste"},
    "claude": {"driver":"generic","route":"cmux","launch":"claude","model_style":"flag","model_flag":"--model","default_model":"opus"},
    "codex": {"driver":"generic","route":"cmux","launch":"codex","model_style":"flag","model_flag":"--model","default_model":"gpt-5.4"}
  }
}
JSON
}

agent_config_load_json() {
    local file directory
    file="$(agent_config_file)"
    if [ ! -e "$file" ] && [ ! -L "$file" ]; then
        directory="$(dirname -- "$file")"
        # Top-level config consumers load once; internal lookups can run in subshells.
        if [ "${1:-}" = warn ] && { [ -f "$directory/harnesses.json" ] || [ -f "$directory/profiles.json" ]; }; then
            printf '%s: warning: legacy harnesses.json or profiles.json found; migrate to %s (see ./install.sh --init-config)\n' "$AGENT_CMD" "$file" >&2
        fi
        agent_config_builtin
        return
    fi
    if ! jq -e -s '
        def remove_inherited_pair($user; $single; $plural):
            if ($user | has($single) and (has($plural) | not)) then del(.[$plural])
            elif ($user | has($plural) and (has($single) | not)) then del(.[$single])
            else . end;
        if length != 2 or (.[1] | type != "object") then error("expected one config object") else . end |
        .[1] as $user |
        .[0] |
        reduce ($user.roles // {} | to_entries[] | .key as $role |
            (.value.harnesses // {} | keys[]) | ["roles", $role, "harnesses", .]) as $path (. ;
            ($user | getpath($path)) as $override |
            if getpath($path) == null then .
            else setpath($path; (getpath($path) | remove_inherited_pair($override; "model"; "models"))) end) |
        reduce ($user.harness_info // {} | keys[]) as $name (. ;
            if .harness_info[$name] == null then .
            else .harness_info[$name] |= remove_inherited_pair($user.harness_info[$name]; "default_model"; "default_models") end) |
        . * $user | {default_role, roles, harness_info}
    ' <(agent_config_builtin) "$file" 2>/dev/null; then
        printf '%s: invalid JSON config: %s\n' "$AGENT_CMD" "$file" >&2
        return 1
    fi
}

agent_config_json() {
    if [ -n "${AGENT_CONFIG_JSON_CACHE:-}" ]; then
        printf '%s\n' "$AGENT_CONFIG_JSON_CACHE"
    else
        agent_config_load_json
    fi
}

agent_harness_known() {
    local p="$1"
    agent_config_json | jq -e --arg p "$p" '.harness_info[$p] != null' >/dev/null
}

agent_harness_field() {
    local p="$1" field="$2"
    agent_config_json | jq -r --arg p "$p" --arg f "$field" '.harness_info[$p][$f] // empty'
}

agent_harness_find_bin() {
    local launch executable arguments directory found
    launch="$(agent_harness_field "$1" launch)" || return 1
    read -r executable arguments <<< "$launch"
    [ -n "$executable" ] || return 1
    case "$executable" in '~/'*) executable="$HOME/${executable#\~/}";; esac
    if found="$(command -v "$executable")" && [ -f "$found" ] && [ -x "$found" ]; then
        case "$found" in /*) ;; *) found="$PWD/$found";; esac
        printf '%s\n' "$found"
        return 0
    fi
    [[ "$executable" != */* ]] || return 1
    for directory in "$HOME/.opencode/bin" "$HOME/.local/bin"; do
        if [ -f "$directory/$executable" ] && [ -x "$directory/$executable" ]; then
            printf '%s\n' "$directory/$executable"
            return 0
        fi
    done
    return 1
}

agent_harness_spawn_cwd() {
    local harness="$1" dir
    dir="$(agent_harness_field "$harness" spawn_cwd)" || return 1
    case "$dir" in
        '') printf '%s\n' "$PWD"; return;;
        '~') dir="$HOME";;
        '~/'*) dir="$HOME/${dir#\~/}";;
    esac
    if ! (CDPATH= cd -- "$dir" && pwd -P) 2>/dev/null; then
        printf '%s: inaccessible spawn_cwd for %s: %s\n' "$AGENT_CMD" "$harness" "$dir" >&2
        return 1
    fi
}

agent_harness_names() {
    agent_config_json | jq -r '.harness_info | keys[]'
}

agent_role_resolve() {
    agent_config_json | jq -ce --arg role "$1" --arg harness "$2" '
        . as $config |
        .roles[$role] as $settings |
        (if $harness == "" then $settings.default_harness // "opencode" else $harness end) as $selected |
        {harness:$selected, configured:($config.roles | has($role)), settings:($settings.harnesses[$selected] // {})}
    '
}

agent_operation_unlock() {
    local lock requested="${1:-}" remaining=()
    for lock in ${AGENT_OPERATION_LOCKS[@]+"${AGENT_OPERATION_LOCKS[@]}"}; do
        if [ -n "$requested" ] && [ "$lock" != "$requested" ]; then
            remaining+=("$lock")
            continue
        fi
        if [ "$(cat "$lock/owner" 2>/dev/null)" = "${AGENT_OPERATION_OWNER:-}" ]; then
            rm -f "$lock/owner"
            rmdir "$lock" 2>/dev/null || true
        fi
    done
    AGENT_OPERATION_LOCKS=(${remaining[@]+"${remaining[@]}"})
}

agent_operation_lock() {
    local lock="$1" stale_after="${2:-30}" deadline host pid token stamp observed
    deadline=$(( $(date +%s) + ${CMUX_MUNICATE_LOCK_TIMEOUT_SECS:-30} ))
    while ! mkdir "$lock" 2>/dev/null; do
        # Badge cleanup can remove its now-empty parent between contenders.
        if [ "$stale_after" -eq 60 ] && [ ! -d "${lock%/*}" ]; then
            mkdir -p "${lock%/*}" || return 1
        fi
        host=""; pid=""
        if [ -r "$lock/owner" ]; then
            observed="$(cat "$lock/owner" 2>/dev/null || true)"
            read -r host pid token < "$lock/owner" || true
            stamp=""
            [ "$stale_after" -ne 60 ] || stamp="$(municate_mtime "$lock")"
            if { [ "$host" = "$(municate_hostid)" ] && [[ "$pid" =~ ^[0-9]+$ ]] && ! kill -0 "$pid" 2>/dev/null; } ||
                { [ "$stale_after" -eq 60 ] && [[ "$stamp" =~ ^[0-9]+$ ]] && [ $(( $(date +%s) - stamp )) -gt "$stale_after" ]; }; then
                # Only one contender may reap a dead owner; recheck after
                # acquiring the reaper so a new owner is never removed.
                if mkdir "$lock/reap" 2>/dev/null; then
                    if [ "$(cat "$lock/owner" 2>/dev/null)" = "$observed" ]; then rm -f "$lock/owner"; fi
                    rmdir "$lock/reap" 2>/dev/null || true
                    rmdir "$lock" 2>/dev/null || true
                fi
            fi
        else
            stamp="$(municate_mtime "$lock")"
            if [[ "$stamp" =~ ^[0-9]+$ ]] && [ $(( $(date +%s) - stamp )) -ge "$stale_after" ]; then
                rmdir "$lock" 2>/dev/null || true
            fi
        fi
        [ "$(date +%s)" -lt "$deadline" ] || {
            echo "${AGENT_CMD}: timed out waiting for $lock" >&2; return 1;
        }
        sleep 0.1
    done
    AGENT_OPERATION_LOCKS+=("$lock")
    [ -n "${AGENT_OPERATION_OWNER:-}" ] || AGENT_OPERATION_OWNER="$(municate_hostid) $$ $RANDOM"
    printf '%s\n' "$AGENT_OPERATION_OWNER" > "$lock/owner"
    trap 'agent_operation_unlock' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

agent_registry_update() (
    # The subshell must not release locks held by its parent (e.g. spawn).
    AGENT_OPERATION_LOCKS=()
    AGENT_OPERATION_OWNER=""
    agent_operation_lock "$CMUX_MUNICATE_DIR/registry.lock" || exit 1
    local tmp
    tmp="$(mktemp "$CMUX_MUNICATE_SESSIONS_FILE.tmp.XXXXXX")"
    trap 'rm -f "$tmp"; agent_operation_unlock' EXIT
    jq "$@" "$CMUX_MUNICATE_SESSIONS_FILE" > "$tmp" && mv "$tmp" "$CMUX_MUNICATE_SESSIONS_FILE"
)


. "$AGENT_BIN_DIR/drivers/generic.sh"
. "$AGENT_BIN_DIR/drivers/agy.sh"
. "$AGENT_BIN_DIR/drivers/grok.sh"
. "$AGENT_BIN_DIR/drivers/opencode.sh"
. "$AGENT_BIN_DIR/lib/registry.sh"

agent_driver_has_hook() {
    case "$1" in
        generic|agy|grok|opencode) declare -F "${1}_$2" >/dev/null;;
        *) return 1;;
    esac
}

municate_deliver_session() {
    local address="$1" text="$2" event="${3:-}" name="${4:-}" location workspace surface harness driver="" frame_bus="" target sid
    if [ -n "$name" ] && ! municate_is_opencode_target "$address"; then
        target="$(municate_cmux_target "$name")" || return 1
        if [[ "$target" == *$'\t'* ]]; then
            IFS=$'\t' read -r workspace surface driver sid <<< "$target"
            text="$(municate_cmux_doorbell "$event" "$(municate_frame_suffix)")" || return 1
            "${driver}_deliver" "$surface" "$text" "$event" "$workspace" "$sid"
            return
        fi
        address="$target"
    fi
    if municate_is_opencode_target "$address"; then
        opencode_deliver "$address" "$text" "$event"
        return
    fi
    location="$(municate_cmux_tree 2>/dev/null | jq -r --arg a "$address" '
        first(.windows[].workspaces[] | .id as $w | .panes[].surfaces[] |
            select(.type == "terminal" and (.id == $a or .ref == $a)) | [$w,.id] | @tsv) // empty')" || location=""
    if [ -n "$name" ] && [ -z "$location" ]; then
        echo "$AGENT_CMD: recipient '$name' is not reachable" >&2
        return 1
    fi
    IFS=$'\t' read -r workspace surface <<< "$location"
    surface="${surface:-$address}"
    if [ -z "$name" ]; then name="$(municate_name_by_address "$address" "$surface")"; fi
    harness="$(jq -r --arg n "$name" '.meta[$n].harness // empty' "$CMUX_MUNICATE_SESSIONS_FILE")"
    if [ -n "$harness" ]; then
        driver="$(agent_harness_field "$harness" driver)"
    elif [ -n "$workspace" ] && [ -f "$(municate_pending_dir "$workspace")/$surface.state" ]; then
        driver=agy
    elif [ -n "$workspace" ] && [ -f "$(municate_pending_dir "$workspace")/$surface.grok.state" ]; then
        driver=grok
    fi
    if [ -n "$event" ]; then
        frame_bus="$(municate_frame_suffix)"
        text="$(municate_cmux_doorbell "$event" "$frame_bus")" || return 1
    fi
    if [ "$driver" != generic ] && [ "$driver" != opencode ] && [ -n "$workspace" ] && agent_driver_has_hook "$driver" deliver; then
        "${driver}_deliver" "$surface" "$text" "$event" "$workspace"
    else
        generic_deliver "$surface" "$text" "$event"
    fi
}
