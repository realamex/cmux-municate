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
        --slurpfile hot "$CMUX_MUNICATE_SESSIONS_FILE" --slurpfile cold "$archive" --rawfile log "$CMUX_MUNICATE_FILE" '
        def epoch: if type == "number" then . elif type == "string" then (try fromdateiso8601 catch 0) else 0 end;
        ($live | split("\n") | map({key:.,value:true}) | from_entries) as $live_set |
        ($hot[0]) as $registry |
        (reduce ($log | split("\n")[] | fromjson? | objects) as $e
          ({activity:{}, roots:{}, threads:{}};
           ($e.ts | epoch) as $ts |
           .activity[$e.from] = ([.activity[$e.from] // 0,$ts] | max) |
           .activity[$e.to] = ([.activity[$e.to] // 0,$ts] | max) |
           (if $e.ref == null then $e.id else .roots[$e.ref] // $e.ref end) as $root |
           .roots[$e.id] = $root |
           if $e.type == "send" then .
           elif $e.type == "ask" and $e.status == "open" then .threads[$root] = [$e.from,$e.to]
           else del(.threads[$root]) end)) as $history |
        ($history.threads | map(.[]) |
           map({key:.,value:true}) | from_entries) as $protected |
        def live: (.value | startswith("opencode:")) or $live_set[.value] == true;
        ($registry.sessions | to_entries |
          {dead: map(select(live | not) | .key), live: map(select(live))}) as $groups |
        ($groups.live | map(.key as $n | . + {active: ([$history.activity[$n] // 0,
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

# 0: indexed/revived, 1: absent, 2: unknown, 3: confirmed gone.
municate_revive() (
    local name="$1" entry address status=0 live tmp hot
    [ -f "$CMUX_MUNICATE_ARCHIVE_FILE" ] || exit 1
    AGENT_OPERATION_LOCKS=() AGENT_OPERATION_OWNER=""
    agent_operation_lock "$CMUX_MUNICATE_DIR/registry.lock" || exit 2
    if jq -e --arg n "$name" '.sessions | has($n)' "$CMUX_MUNICATE_SESSIONS_FILE" >/dev/null; then exit 0; fi
    entry="$(jq -ce --arg n "$name" '.[$n] // empty' "$CMUX_MUNICATE_ARCHIVE_FILE")" || exit 1
    address="$(jq -er '.address' <<< "$entry")" || exit 2
    if municate_is_opencode_target "$address"; then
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
