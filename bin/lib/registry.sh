# Modified from 0xNekr/cmux-bus (Apache-2.0) by realamex, 2026.

municate_prune_after_dismiss() (
    local now last=0 inventory report stamp cutoff
    jq -e '.sessions | length > 30' "$CMUX_MUNICATE_SESSIONS_FILE" >/dev/null || exit 0
    stamp="$CMUX_MUNICATE_DIR/.last_prune"
    now="$(date +%s)"
    [ ! -f "$stamp" ] || read -r last < "$stamp" || true
    [[ "$last" =~ ^[0-9]+$ ]] || last=0
    [ "$((now - last))" -ge 86400 ] || exit 0
    local days="${CMUX_MUNICATE_STALE_DAYS:-3}"
    [[ "$days" =~ ^[0-9]{1,6}$ ]] || days=3
    cutoff=$((now - 10#$days * 86400))
    AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
    agent_operation_lock "$CMUX_MUNICATE_DIR/registry.lock" || exit 1
    [ ! -f "$stamp" ] || read -r last < "$stamp" || true
    [[ "$last" =~ ^[0-9]+$ ]] || last=0
    [ "$((now - last))" -ge 86400 ] || exit 0
    jq -e '.sessions | length > 30' "$CMUX_MUNICATE_SESSIONS_FILE" >/dev/null || exit 0
    inventory="$(municate_live_surfaces confirmed)" || exit 0
    report="$(mktemp "$CMUX_MUNICATE_DIR/.prune.XXXXXX")" || exit 1
    trap 'rm -f "$report" "$report.hot" "$report.cold" "$report.stamp"; agent_operation_unlock' EXIT
    local archive="$CMUX_MUNICATE_ARCHIVE_FILE"
    [ -f "$archive" ] || archive=/dev/null
    jq -n --argjson now "$now" --argjson cutoff "$cutoff" --arg live "$inventory" \
        --slurpfile hot "$CMUX_MUNICATE_SESSIONS_FILE" --slurpfile cold "$archive" --rawfile log "$CMUX_MUNICATE_FILE" "$MUNICATE_JQ_THREADS"'
        def epoch: if type == "number" then . elif type == "string" then (try fromdateiso8601 catch 0) else 0 end;
        ($live | split("\n") | map({key:.,value:true}) | from_entries) as $live_set |
        ($hot[0]) as $registry |
         ($log | events) as $events |
         (reduce $events[] as $e
           ({};
           ($e.ts | epoch) as $ts |
            .[$e.from] = ([.[$e.from] // 0,$ts] | max) |
            .[$e.to] = ([.[$e.to] // 0,$ts] | max))) as $activity |
         ($events | event_index as $m | open_asks($m) | map(.last | .from,.to) |
           map({key:.,value:true}) | from_entries) as $protected |
        def live: (.value | startswith("opencode:")) or $live_set[.value] == true;
        ($registry.sessions | to_entries |
          {dead: map(select(live | not) | .key), live: map(select(live))}) as $groups |
         ($groups.live | map(.key as $n | . + {active: ([$activity[$n] // 0,
          (($registry.meta[$n].registered_at // $registry.meta[$n].spawned_at) | epoch)] | max)}) |
          map(select($protected[.key] != true)) | sort_by(.active,.key)) as $eligible |
        ($eligible | map(select(.active < $cutoff))) as $stale |
        ([0, (($groups.live | length) - ($stale | length) - 60)] | max) as $overflow |
        ($stale + ($eligible | map(select(.active >= $cutoff)) | .[:$overflow])) as $evicted |
        ($groups.dead + ($evicted | map(.key)) | map([.])) as $remove |
        {hot: ($registry | .sessions |= delpaths($remove) | .meta |= ((. // {}) | delpaths($remove))),
         cold: (($cold[0] // {}) + ($evicted | map({key:.key,value:{address:.value,
                  meta:($registry.meta[.key] // {}), archived_at:$now}}) | from_entries) |
                 to_entries | to_entries | sort_by(.value.value.archived_at,.key) |
                 .[-5000:] | map(.value) | from_entries)}
    ' > "$report" || exit 1
    jq '.hot' "$report" > "$report.hot" && jq '.cold' "$report" > "$report.cold" &&
        printf '%s\n' "$now" > "$report.stamp" &&
        mv "$report.cold" "$CMUX_MUNICATE_ARCHIVE_FILE" &&
        mv "$report.hot" "$CMUX_MUNICATE_SESSIONS_FILE" && mv "$report.stamp" "$stamp"
)

municate_pane_session_id() {
    local driver="$1" workspace="$2" surface="$3" suffix
    case "$driver" in agy) suffix=.state;; grok) suffix=.grok.state;; *) return 1;; esac
    [[ "$workspace" =~ ^[[:xdigit:]-]+$ && "$surface" =~ ^[[:xdigit:]-]+$ ]] || return 1
    jq -er --arg driver "$driver" 'select(.state != "ended") |
        ((.session_id | strings | select(length > 0)) // (if $driver == "agy" then .conversation else null end)) |
        strings | select(length > 0)' "$(municate_pending_dir "$workspace")/$surface$suffix" 2>/dev/null
}

municate_pane_driver() {
    local harness="$1" workspace="$2" surface="$3" dir
    if [ -n "$harness" ]; then
        agent_harness_field "$harness" driver
        return
    fi
    dir="$(municate_pending_dir "$workspace")"
    if [ -f "$dir/$surface.state" ]; then echo agy
    elif [ -f "$dir/$surface.grok.state" ]; then echo grok
    fi
}

municate_terminal_inventory() {
    municate_cmux_tree | jq -r '
        def address: type == "string" and length > 0;
        if all(.windows[]; (.workspaces | type == "array") and all(.workspaces[];
            (.id | address) and (.panes | type == "array") and all(.panes[];
            (.surfaces | type == "array") and all(.surfaces[]; .type != "terminal" or (.id | address))))) then
            .windows[].workspaces[] | .id as $w | .panes[].surfaces[] |
            select(.type == "terminal") | [$w,.id,(.ref // "")] | @tsv
        else error("incomplete cmux inventory") end'
}

# 0: live elsewhere, 1: no match, 2: inventory unavailable.
municate_sid_live_elsewhere() {
    local driver="$1" sid="$2" exclude="${3:-}" inventory workspace surface ref
    inventory="$(municate_terminal_inventory)" || return 2
    while IFS=$'\t' read -r workspace surface ref; do
        [ -n "$surface" ] || continue
        if [ -n "$exclude" ] && { [ "$surface" = "$exclude" ] || [ "$ref" = "$exclude" ]; }; then continue; fi
        [ "$(municate_pane_session_id "$driver" "$workspace" "$surface")" != "$sid" ] || return 0
    done <<< "$inventory"
    return 1
}

# Returns the verified workspace, canonical surface, driver and session ID. Caller holds registry.lock.
municate_bound_location() {
    local name="$1" address="$2" meta="$3" inventory workspace surface ref driver harness bound_driver sid found="" count=0
    sid="$(jq -r '.session_id' <<< "$meta")" || return 1
    harness="$(jq -r '.harness // empty' <<< "$meta")" || return 1
    bound_driver="$(jq -r '.session_driver // empty' <<< "$meta")" || return 1
    if [ -z "$bound_driver" ] && [ -n "$harness" ]; then
        bound_driver="$(agent_harness_field "$harness" driver)" || return 1
        case "$bound_driver" in agy|grok) ;; *) return 1;; esac
    fi
    inventory="$(municate_terminal_inventory)" || return 1
    while IFS=$'\t' read -r workspace surface ref; do
        [ -n "$surface" ] || continue
        driver="${bound_driver:-$(municate_pane_driver "$harness" "$workspace" "$surface")}" || return 1
        [ "$(municate_pane_session_id "$driver" "$workspace" "$surface")" = "$sid" ] || continue
        if [ "$address" = "$surface" ] || [ "$address" = "$ref" ]; then
            printf '%s\t%s\t%s\t%s\n' "$workspace" "$surface" "$driver" "$sid"
            return
        fi
        printf -v found '%s\t%s\t%s\t%s' "$workspace" "$surface" "$driver" "$sid"
        count=$((count + 1))
    done <<< "$inventory"
    if [ "$count" -ne 1 ]; then
        echo "$AGENT_CMD: recipient '$name' has $count matching live panes; delivery blocked" >&2
        return 1
    fi
    printf '%s\n' "$found"
}

municate_initial_pane_binding() {
    local driver sid
    driver="$(municate_pane_driver "$1" "$2" "$3")" || return 1
    if sid="$(municate_pane_session_id "$driver" "$2" "$3")"; then
        jq -nc --arg sid "$sid" --arg driver "$driver" '{session_id:$sid,session_driver:$driver}'
    else
        echo '{}'
    fi
}

municate_cmux_target() (
    local name="$1" entry address meta location surface workspace tmp
    AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
    agent_operation_lock "$CMUX_MUNICATE_DIR/registry.lock" || exit 1
    entry="$(jq -ce --arg n "$name" '[.sessions[$n],(.meta[$n] // {})] | select(.[0] != null)' "$CMUX_MUNICATE_SESSIONS_FILE")" || exit 1
    address="$(jq -r '.[0]' <<< "$entry")" || exit 1
    meta="$(jq -c '.[1]' <<< "$entry")" || exit 1
    if municate_is_opencode_target "$address"; then
        printf '%s\n' "$address"
        exit 0
    fi
    if jq -e '(.session_id // "") != ""' <<< "$meta" >/dev/null; then
        location="$(municate_bound_location "$name" "$address" "$meta")" || exit 1
        IFS=$'\t' read -r workspace surface _ <<< "$location"
        if [ "$surface" != "$address" ]; then
            tmp="$(mktemp "$CMUX_MUNICATE_SESSIONS_FILE.tmp.XXXXXX")" || exit 1
            trap "rm -f $(printf '%q' "$tmp"); agent_operation_unlock" EXIT
            jq --arg n "$name" --arg a "$surface" '.sessions[$n] = $a' "$CMUX_MUNICATE_SESSIONS_FILE" > "$tmp" &&
                mv "$tmp" "$CMUX_MUNICATE_SESSIONS_FILE" || exit 1
        fi
        printf '%s\n' "$location"
    else
        printf '%s\n' "$address"
    fi
)

municate_event_session_id() {
    [ -n "$2" ] || return 0
    jq -r --argjson e "$2" '.meta[$e.to].session_id // empty' "$1/sessions.json"
}

municate_bind_pane_hook() (
    local driver="$1" workspace="$2" surface="$3" sid="$4" state_file="$5" name harness tmp ref="" terminal
    [ -n "$sid" ] || exit 0
    municate_set_paths || exit 1
    [ -s "$CMUX_MUNICATE_SESSIONS_FILE" ] || exit 0
    if jq -e 'any(.sessions[]; startswith("surface:"))' "$CMUX_MUNICATE_SESSIONS_FILE" >/dev/null &&
        terminal="$(municate_cmux_terminal "$surface" 2>/dev/null)"; then
        ref="$(jq -r '.ref // empty' <<< "$terminal")" || exit 1
    fi
    AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
    CMUX_MUNICATE_LOCK_TIMEOUT_SECS=1 agent_operation_lock "$CMUX_MUNICATE_DIR/registry.lock" || exit 1
    CMUX_MUNICATE_LOCK_TIMEOUT_SECS=1 agent_operation_lock "$state_file.lock" || exit 1
    [ "$(municate_pane_session_id "$driver" "$workspace" "$surface")" = "$sid" ] || exit 0
    while IFS=$'\t' read -r name harness; do
        [ -n "$name" ] || continue
        [ "$(municate_pane_driver "$harness" "$workspace" "$surface")" = "$driver" ] || continue
        tmp="$(mktemp "$CMUX_MUNICATE_SESSIONS_FILE.tmp.XXXXXX")" || exit 1
        trap "rm -f $(printf '%q' "$tmp"); agent_operation_unlock" EXIT
        # Record the driver with an inferred binding so a later search does not
        # accidentally match the same opaque ID in the other driver's files.
        jq --arg n "$name" --arg sid "$sid" --arg driver "$driver" '
            .meta[$n] += {session_id:$sid} + (if (.meta[$n].harness // "") == "" then {session_driver:$driver} else {} end)' \
            "$CMUX_MUNICATE_SESSIONS_FILE" > "$tmp" &&
            mv "$tmp" "$CMUX_MUNICATE_SESSIONS_FILE" || exit 1
    done < <(jq -r --arg s "$surface" --arg ref "$ref" '. as $r | .sessions | to_entries[] |
        select((.value == $s or ($ref != "" and .value == $ref)) and (($r.meta[.key].session_id // "") == "")) |
        [.key,($r.meta[.key].harness // "")] | @tsv' "$CMUX_MUNICATE_SESSIONS_FILE")

    agent_driver_has_hook "$driver" initial_doorbell || exit 0
    local entries entry bound_driver candidate="" candidate_sid status=0 doorbell kind from event_id suffix expected_suffix
    entries="$(jq -c --arg s "$surface" --arg ref "$ref" --arg sid "$sid" '
        . as $r | if any(.meta[]?; .session_id == $sid) then empty else .sessions | to_entries[] |
          select(.value == $s or ($ref != "" and .value == $ref)) |
          {name:.key,meta:$r.meta[.key]} | select((.meta.session_id // "") != "") end' "$CMUX_MUNICATE_SESSIONS_FILE")" || exit 1
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        bound_driver="$(jq -r '.meta.session_driver // empty' <<< "$entry")" || exit 1
        if [ -z "$bound_driver" ]; then
            harness="$(jq -r '.meta.harness // empty' <<< "$entry")" || exit 1
            bound_driver="$(municate_pane_driver "$harness" "$workspace" "$surface")" || exit 1
        fi
        [ "$bound_driver" = "$driver" ] || continue
        [ -z "$candidate" ] || exit 0
        candidate="$(jq -r '.name' <<< "$entry")" || exit 1
        candidate_sid="$(jq -r '.meta.session_id' <<< "$entry")" || exit 1
    done <<< "$entries"
    [ -n "$candidate" ] || exit 0

    doorbell="$("${driver}_initial_doorbell" "$sid" 2>/dev/null)" || exit 0
    IFS=$'\t' read -r kind from event_id suffix <<< "$doorbell"
    [[ "$from" =~ ^[a-zA-Z0-9_-]+$ && "$event_id" =~ ^[A-Za-z0-9]+$ ]] || exit 0
    expected_suffix="$(municate_frame_suffix)" || exit 1
    if [ "$CMUX_MUNICATE_DIR" = "$(municate_root)/default" ] && [[ "$suffix" == '' || "$suffix" == channel=default ]]; then
        :
    else
        [ "$suffix" = "$expected_suffix" ] || exit 0
    fi
    jq -nRe --arg id "$event_id" --arg kind "$kind" --arg from "$from" --arg to "$candidate" '
        first(inputs | fromjson? | objects | select(.id == $id and .type == $kind and .from == $from and .to == $to))' \
        "$CMUX_MUNICATE_FILE" >/dev/null 2>&1 || exit 0
    municate_sid_live_elsewhere "$driver" "$candidate_sid" "$surface" || status=$?
    [ "$status" -eq 1 ] || exit 0

    tmp="$(mktemp "$CMUX_MUNICATE_SESSIONS_FILE.tmp.XXXXXX")" || exit 1
    trap "rm -f $(printf '%q' "$tmp"); agent_operation_unlock" EXIT
    jq --arg n "$candidate" --arg sid "$sid" '.meta[$n].session_id = $sid' "$CMUX_MUNICATE_SESSIONS_FILE" > "$tmp" &&
        mv "$tmp" "$CMUX_MUNICATE_SESSIONS_FILE" || exit 1
    exit 0
)

# 0: indexed/revived, 1: absent, 2: unknown, 3: confirmed gone or blocked.
municate_revive() (
    local name="$1" entry address status=0 live tmp hot location workspace surface
    [ -f "$CMUX_MUNICATE_ARCHIVE_FILE" ] || exit 1
    AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
    agent_operation_lock "$CMUX_MUNICATE_DIR/registry.lock" || exit 2
    if jq -e --arg n "$name" '.sessions | has($n)' "$CMUX_MUNICATE_SESSIONS_FILE" >/dev/null; then exit 0; fi
    entry="$(jq -ce --arg n "$name" '.[$n] // empty' "$CMUX_MUNICATE_ARCHIVE_FILE")" || exit 1
    address="$(jq -er '.address' <<< "$entry")" || exit 2
    if ! municate_is_opencode_target "$address" && jq -e '(.meta.session_id // "") != ""' <<< "$entry" >/dev/null; then
        location="$(municate_bound_location "$name" "$address" "$(jq -c '.meta' <<< "$entry")")" || exit 3
        IFS=$'\t' read -r workspace surface _ <<< "$location"
        entry="$(jq -c --arg a "$surface" '.address = $a' <<< "$entry")" || exit 2
    elif municate_is_opencode_target "$address"; then
        municate_opencode_session_alive "${address#opencode:}" || status=$?
    else
        live="$(municate_live_surfaces confirmed)" || exit 2
        grep -qxF -- "$address" <<< "$live" || status=1
    fi
    [ "$status" -ne 2 ] || exit 2
    tmp="$(mktemp "$CMUX_MUNICATE_DIR/.revive.XXXXXX")" || exit 2
    hot="$tmp.hot"
    trap 'rm -f "$tmp" "$hot"; agent_operation_unlock' EXIT
    jq --arg n "$name" 'del(.[$n])' "$CMUX_MUNICATE_ARCHIVE_FILE" > "$tmp" || exit 2
    if [ "$status" -eq 0 ]; then
        jq --arg n "$name" --argjson e "$entry" '.sessions[$n] = $e.address | .meta[$n] = $e.meta' \
            "$CMUX_MUNICATE_SESSIONS_FILE" > "$hot" && mv "$hot" "$CMUX_MUNICATE_SESSIONS_FILE" || exit 2
    else
        echo "$AGENT_CMD: archived session '$name' has expired" >&2
    fi
    mv "$tmp" "$CMUX_MUNICATE_ARCHIVE_FILE" || exit 2
    [ "$status" -eq 0 ] || exit 3
)
