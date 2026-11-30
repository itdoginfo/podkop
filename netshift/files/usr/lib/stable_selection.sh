# shellcheck shell=ash

# Build the opt-in automatic selector alongside the normal URLTest. The
# normal URLTest handles cold start, loss of the entire probe target and groups
# outside the supported size. A user's manual pick stays on the outer selector.
stable_selection_configure() {
    local section="$1" urltest_tag="$2" members="$3" mode priority stable_tag
    config_get_bool mode "$section" "stable_selection" 0
    config_get_bool priority "$section" "priority_mode" 0
    [ "$mode" -eq 1 ] && [ "$priority" -eq 0 ] || return 0
    printf '%s' "$members" | jq -e 'length >= 2 and length <= 8' >/dev/null || return 0

    stable_tag="$(get_outbound_tag_by_section "$section-stable")"
    members="$(printf '%s' "$members" | jq -c --arg warmup "$urltest_tag" '[$warmup] + .')" || return 0
    config="$(sing_box_cm_add_selector_outbound "$config" "$stable_tag" "$members" "$urltest_tag" "false")" || return 1
    selector_outbounds="$(printf '%s' "$selector_outbounds" | jq -c --arg tag "$stable_tag" '. + [$tag]')"
    selector_default="$stable_tag"
}

# One positive result makes the round interpretable. If every probe fails,
# there is no evidence whether all servers or only the probe target are down.
# Only the active server may ride through one missed probe before fallback.
stable_selection_rank() {
    local history="$1" probes="$2" current="$3" tolerance="$4"
    jq -nc --argjson old "$history" --argjson probes "$probes" --arg current "$current" --argjson tolerance "$tolerance" '
        def median:
            sort | length as $n |
            if $n % 2 == 0 then (.[($n / 2) - 1] + .[$n / 2]) / 2
            else .[($n / 2 | floor)] end;
        ($probes | map_values((. // 0) as $v | if ($v | type) == "number" and $v > 0 then $v else 0 end)) as $round |
        if ($round | any(. > 0) | not) then {history: $old, pick: null}
        else
            (reduce ($round | to_entries[]) as $p ({}; .[$p.key] = ((($old[$p.key] // []) + [$p.value]) | .[-5:]))) as $history |
            ($history | to_entries | map(
                .value as $samples | ($samples | map(select(. > 0))) as $ok |
                select(($samples | length) == 5 and ($ok | length) >= 4 and
                    ($samples[-1] > 0 or (.key == $current and $samples[-2] > 0))) |
                {name: .key, median: ($ok | median), failures: (5 - ($ok | length)), missed: ($samples[-1] == 0)}
            ) | sort_by(.missed, .failures, .median, .name)) as $ranked |
            ($ranked[0] // null) as $best |
            ($ranked | map(select(.name == $current)) | .[0]) as $active |
            {history: $history, pick:
                (if $active and ($active.missed | not) and $active.failures == $best.failures and $active.median <= ($best.median + $tolerance)
                 then $active.name else $best.name end)}
        end'
}

stable_selection_check() {
    local section="$1" section_tag stable_tag urltest_tag encoded current probes history result pick url timeout tolerance mode
    config_get_bool mode "$section" "stable_selection" 0
    [ "$mode" -eq 1 ] || return 0
    section_is_disabled "$section" && return 0
    [ "$(date +%s)" -lt "$STABLE_SELECTION_DEADLINE" ] || return 0

    section_tag="$(get_outbound_tag_by_section "$section")"
    stable_tag="$(get_outbound_tag_by_section "$section-stable")"
    urltest_tag="$(get_outbound_tag_by_section "$section-urltest")"
    current="$(printf '%s' "$STABLE_SELECTION_PROXIES" | jq -er --arg section "$section_tag" --arg stable "$stable_tag" '
        select(.proxies[$section].now == $stable) | .proxies[$stable].now | strings' 2>/dev/null)" || return 0

    config_get url "$section" "urltest_testing_url" "$LATENCY_TEST_URL_DEFAULT"
    case "$url" in https://*) ;; *) url="$LATENCY_TEST_URL_DEFAULT" ;; esac
    config_get tolerance "$section" "urltest_tolerance" 50
    case "$tolerance" in "" | *[!0-9]*) tolerance=50 ;; esac
    timeout=5000

    encoded="$(printf '%s' "$urltest_tag" | jq -sRr @uri)"
    probes="$(curl -fGs -m 6 --header "$PRIORITY_CLASH_AUTH" \
        --data-urlencode "url=$url" --data-urlencode "timeout=$timeout" \
        "$PRIORITY_CLASH_URL/group/$encoded/delay" 2>/dev/null)" || return 0
    # The URLTest's public member tags are the keys in its delay result.
    probes="$(printf '%s' "$STABLE_SELECTION_PROXIES" | jq -ce --arg tag "$urltest_tag" --argjson result "$probes" '
        select(($result | type) == "object") |
        reduce (.proxies[$tag].all // [])[] as $node ({}; .[$node] = ($result[$node] // 0))' 2>/dev/null)" || return 0

    history="$(cat "$STABLE_SELECTION_DIR/$section.json" 2>/dev/null)" || history='{}'
    result="$(stable_selection_rank "$history" "$probes" "$current" "$tolerance")" || return 0
    printf '%s' "$result" | jq -c '.history' > "$STABLE_SELECTION_DIR/$section.json"
    pick="$(printf '%s' "$result" | jq -r '.pick // empty')"
    [ -n "$pick" ] || pick="$urltest_tag"
    [ "$pick" != "$current" ] || return 0

    encoded="$(printf '%s' "$stable_tag" | jq -sRr @uri)"
    if jq -nc --arg name "$pick" '{name:$name}' | curl -fsS -m 3 -X PUT --header "$PRIORITY_CLASH_AUTH" \
        --header 'Content-Type: application/json' --data-binary @- "$PRIORITY_CLASH_URL/proxies/$encoded" >/dev/null; then
        log "Stable selection for section '$section': switched from '$current' to '$pick'" "info"
    fi
}

stable_selection_collect() {
    local enabled
    config_get_bool enabled "$1" "stable_selection" 0
    [ "$enabled" -ne 1 ] || STABLE_SELECTION_SECTIONS="$STABLE_SELECTION_SECTIONS $1"
}

stable_selection_cycle() {
    local section index count checked
    STABLE_SELECTION_SECTIONS=""
    config_foreach stable_selection_collect "section"
    [ -n "$STABLE_SELECTION_SECTIONS" ] || return 0
    priority_clash_setup
    STABLE_SELECTION_PROXIES="$(priority_fetch_proxies)"
    [ -n "$STABLE_SELECTION_PROXIES" ] || return 0
    STABLE_SELECTION_DEADLINE=$(($(date +%s) + PRIORITY_CYCLE_BUDGET))
    # shellcheck disable=SC2086
    set -- $STABLE_SELECTION_SECTIONS
    count=$#
    index="$((${STABLE_SELECTION_RESUME:-0} % count))"
    checked=0
    while [ "$checked" -lt "$count" ] && [ "$(date +%s)" -lt "$STABLE_SELECTION_DEADLINE" ]; do
        eval "section=\${$((index + 1))}"
        stable_selection_check "$section"
        index=$(((index + 1) % count))
        checked=$((checked + 1))
    done
    STABLE_SELECTION_RESUME="$index"
}
