# shellcheck shell=ash
#
# Module: subscription.sh
#
# Purpose:
#   Provides functions for fetching, parsing, caching, and applying proxy
#   subscriptions with HWID headers for OpenWrt/BusyBox ash.

_subscription_md5() {
    if command -v md5sum > /dev/null 2>&1; then
        md5sum | awk '{print $1}'
    else
        md5 -q
    fi
}

subscription_get_device_model() {
    local model=""
    if [ -r /tmp/sysinfo/model ]; then
        model=$(head -n 1 /tmp/sysinfo/model 2> /dev/null | tr -d '\r\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    fi
    if [ -z "$model" ]; then
        model=$(uname -m 2> /dev/null || echo "Unknown")
    fi
    printf '%s\n' "$model"
}

subscription_get_device_os() {
    printf '%s\n' "OpenWrt Linux"
}

subscription_get_ver_os() {
    local ver=""
    if [ -r /etc/os-release ]; then
        ver=$(sed -n 's/^VERSION_ID=["'\'']*\([^"'\'']*\)["'\'']*$/\1/p' /etc/os-release | head -n 1)
        if [ -z "$ver" ]; then
            ver=$(sed -n 's/^OPENWRT_RELEASE=["'\'']*\([^"'\'']*\)["'\'']*$/\1/p' /etc/os-release | head -n 1)
        fi
    fi
    if [ -z "$ver" ]; then
        ver=$(uname -r 2> /dev/null || echo "unknown")
    fi
    printf '%s\n' "$ver"
}

subscription_get_hwid() {
    local custom_hwid="$1"
    if [ -n "$custom_hwid" ]; then
        printf '%s\n' "$custom_hwid"
        return 0
    fi

    local mac="" iface_path="" addr=""
    for iface_path in /sys/class/net/br-lan/address /sys/class/net/eth0/address /sys/class/net/lan/address; do
        if [ -r "$iface_path" ]; then
            addr=$(tr -d '\r\n[:space:]' < "$iface_path" 2> /dev/null | tr 'A-F' 'a-f')
            if [ -n "$addr" ] && [ "$addr" != "00:00:00:00:00:00" ]; then
                mac="$addr"
                break
            fi
        fi
    done

    if [ -z "$mac" ]; then
        for iface_path in /sys/class/net/*/address; do
            [ -r "$iface_path" ] || continue
            addr=$(tr -d '\r\n[:space:]' < "$iface_path" 2> /dev/null | tr 'A-F' 'a-f')
            if [ -n "$addr" ] && [ "$addr" != "00:00:00:00:00:00" ]; then
                mac="$addr"
                break
            fi
        done
    fi

    if [ -z "$mac" ] && [ -r /etc/machine-id ]; then
        mac=$(tr -d '\r\n[:space:]' < /etc/machine-id 2> /dev/null)
    fi

    if [ -z "$mac" ]; then
        mac=$(uname -n 2> /dev/null || echo "podkop")
    fi

    local model
    model=$(subscription_get_device_model)

    printf '%s:%s' "$mac" "$model" | _subscription_md5 | cut -c1-16
}

subscription_get_user_agent() {
    local custom_ua="$1"
    if [ -n "$custom_ua" ]; then
        printf '%s\n' "$custom_ua"
        return 0
    fi

    local sb_ver=""
    if command -v sing-box > /dev/null 2>&1; then
        sb_ver=$(sing-box version 2> /dev/null | head -n 1 | awk '{print $3}')
        sb_ver="${sb_ver#v}"
    fi
    [ -z "$sb_ver" ] && sb_ver="1.12.0"

    printf 'sing-box/%s\n' "$sb_ver"
}

_subscription_base64_decode_file() {
    local infile="$1"
    local outfile="$2"

    [ -s "$infile" ] || return 1

    local cleaned
    cleaned=$(LC_ALL=C tr -d ' \t\r\n' < "$infile" | tr -- '-_' '+/')
    [ -n "$cleaned" ] || return 1

    local len rem pad
    len=${#cleaned}
    rem=$((len % 4))
    if [ "$rem" -eq 1 ]; then
        return 1
    elif [ "$rem" -eq 2 ]; then
        pad="=="
    elif [ "$rem" -eq 3 ]; then
        pad="="
    else
        pad=""
    fi

    if printf '%s%s' "$cleaned" "$pad" | base64 -d > "$outfile" 2> /dev/null && [ -s "$outfile" ]; then
        return 0
    fi

    rm -f "$outfile"
    return 1
}

_subscription_base64_decode_string() {
    local str="$1"
    local tmp_in tmp_out
    tmp_in=$(mktemp)
    tmp_out=$(mktemp)
    printf '%s' "$str" > "$tmp_in"
    if _subscription_base64_decode_file "$tmp_in" "$tmp_out"; then
        cat "$tmp_out"
        rm -f "$tmp_in" "$tmp_out"
        return 0
    fi
    rm -f "$tmp_in" "$tmp_out"
    return 1
}

_subscription_extract_header() {
    local headers_file="$1"
    local header_name="$2"

    [ -f "$headers_file" ] || return 0

    local raw_value
    raw_value=$(
        tr -d '\r' < "$headers_file" |
            awk -v key="$(printf '%s' "$header_name" | tr 'A-Z' 'a-z')" '
                {
                    colon = index($0, ":")
                    if (colon > 0) {
                        h = tolower(substr($0, 1, colon - 1))
                        gsub(/^[ \t]+|[ \t]+$/, "", h)
                        if (h == key) {
                            v = substr($0, colon + 1)
                            gsub(/^[ \t]+|[ \t]+$/, "", v)
                            val = v
                        }
                    }
                }
                END { print val }
            '
    )

    if [ -z "$raw_value" ]; then
        return 0
    fi

    if [ "$(printf '%s' "$header_name" | tr 'A-Z' 'a-z')" = "profile-title" ]; then
        case "$raw_value" in
        base64:*)
            local encoded="${raw_value#base64:}"
            local decoded
            decoded=$(_subscription_base64_decode_string "$encoded")
            if [ -n "$decoded" ]; then
                printf '%s\n' "$decoded"
                return 0
            fi
            ;;
        esac
    fi

    printf '%s\n' "$raw_value"
}

subscription_fetch() {
    local url="$1"
    local body_file="$2"
    local headers_file="$3"
    local hwid="$4"
    local user_agent="$5"
    local http_proxy_address="$6"
    local retries="${7:-3}"

    local device_os ver_os device_model
    device_os=$(subscription_get_device_os)
    ver_os=$(subscription_get_ver_os)
    device_model=$(subscription_get_device_model)

    local attempt=1
    local http_code=""
    local curl_exit=0

    while [ "$attempt" -le "$retries" ]; do
        rm -f "$body_file" "$headers_file"

        if [ -n "$http_proxy_address" ]; then
            http_code=$(
                curl -sL --connect-timeout 10 --max-time 30 \
                    -x "http://$http_proxy_address" \
                    -H "User-Agent: $user_agent" \
                    -H "x-hwid: $hwid" \
                    -H "x-device-os: $device_os" \
                    -H "x-ver-os: $ver_os" \
                    -H "x-device-model: $device_model" \
                    -w '%{http_code}' \
                    -D "$headers_file" \
                    -o "$body_file" \
                    "$url"
            )
            curl_exit=$?
        else
            http_code=$(
                curl -sL --connect-timeout 10 --max-time 30 \
                    -H "User-Agent: $user_agent" \
                    -H "x-hwid: $hwid" \
                    -H "x-device-os: $device_os" \
                    -H "x-ver-os: $ver_os" \
                    -H "x-device-model: $device_model" \
                    -w '%{http_code}' \
                    -D "$headers_file" \
                    -o "$body_file" \
                    "$url"
            )
            curl_exit=$?
        fi

        if [ "$curl_exit" -eq 0 ]; then
            case "$http_code" in
            2??)
                if [ -s "$body_file" ]; then
                    return 0
                fi
                log "Subscription response body is empty (HTTP $http_code)" "warn"
                ;;
            4??)
                log "Subscription server returned HTTP $http_code (check subscription URL or HWID limit)" "warn"
                rm -f "$body_file"
                return 1
                ;;
            *)
                log "Subscription server returned HTTP $http_code (attempt $attempt/$retries)" "warn"
                ;;
            esac
        else
            log "Failed to fetch subscription (curl exit $curl_exit, attempt $attempt/$retries)" "warn"
        fi

        if [ "$attempt" -lt "$retries" ]; then
            sleep 2
        fi
        attempt=$((attempt + 1))
    done

    rm -f "$body_file"
    return 1
}

_subscription_is_sing_box_json() {
    local filepath="$1"
    jq -e '(type == "object" and (.outbounds | type == "array")) or (type == "array")' "$filepath" > /dev/null 2>&1
}

_subscription_parse_sing_box_json() {
    local section="$1"
    local json_file="$2"
    local output_cache_json="$3"
    local udp_over_tcp="${4:-0}"

    local tmp_parsed
    tmp_parsed=$(mktemp)

    if ! jq \
        --arg section "$section" \
        --arg udp_over_tcp "$udp_over_tcp" \
        '
        (["vless","vmess","trojan","shadowsocks","hysteria","hysteria2","tuic","socks","http","anytls","shadowtls"]) as $allowed |
        (if type == "object" then .outbounds else . end)
        | [.[] | select(type == "object" and (.type as $t | $allowed | index($t) != null))]
        | to_entries
        | map(
            .key as $idx |
            .value as $ob |
            ($ob.tag // ("Node " + (($idx + 1) | tostring))) as $orig_tag |
            ($section + "-" + (($idx + 1) | tostring) + "-out") as $new_tag |
            {
                orig_tag: $orig_tag,
                index: ($idx + 1),
                tag: $new_tag,
                name: $orig_tag,
                outbound: $ob
            }
        ) as $items |
        ($items | map({ key: .orig_tag, value: .tag }) | from_entries) as $tag_map |
        {
            format: "json",
            nodes: ($items | map(
                . as $item |
                ($item.outbound
                    | del(.domain_resolver)
                    | .tag = $item.tag
                    | (if has("detour") then
                        if .detour == "direct" or ($tag_map[.detour] == null) then
                            del(.detour)
                        else
                            .detour = $tag_map[.detour]
                        end
                       else . end)
                    | (if $udp_over_tcp == "1" and (.type == "socks" or .type == "shadowsocks") and (.udp_over_tcp == null) then
                        . + { udp_over_tcp: { enabled: true, version: 2 } }
                       else . end)
                ) as $clean_ob |
                {
                    index: $item.index,
                    tag: $item.tag,
                    name: $item.name,
                    outbound: $clean_ob
                }
            ))
        }
        ' "$json_file" > "$tmp_parsed" 2> /dev/null; then
        rm -f "$tmp_parsed"
        return 1
    fi

    local count
    count=$(jq '.nodes | length' "$tmp_parsed" 2> /dev/null || echo 0)
    if [ -z "$count" ] || [ "$count" -eq 0 ]; then
        rm -f "$tmp_parsed"
        return 1
    fi

    mv "$tmp_parsed" "$output_cache_json"
    return 0
}

_subscription_file_has_proxy_uris() {
    local filepath="$1"
    grep -qE '^[[:space:]]*(vless|ss|trojan|hy2|hysteria2|socks4|socks4a|socks5)://' "$filepath"
}

_subscription_parse_links_file() {
    local section="$1"
    local links_file="$2"
    local output_cache_json="$3"

    local tmp_nodes tmp_line_json
    tmp_nodes=$(mktemp)
    tmp_line_json=$(mktemp)
    : > "$tmp_nodes"

    local idx=0
    local line="" scheme="" transport="" raw_frag="" name="" tag=""

    while IFS= read -r line || [ -n "$line" ]; do
        line=$(printf '%s' "$line" | LC_ALL=C tr -d '\r' | LC_ALL=C sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        [ -z "$line" ] && continue
        case "$line" in
        \#* | //*) continue ;;
        esac

        case "$line" in
        *://*)
            scheme="${line%%://*}"
            scheme=$(printf '%s' "$scheme" | tr 'A-Z' 'a-z')
            ;;
        *)
            continue
            ;;
        esac

        case "$scheme" in
        vless | ss | trojan | hy2 | hysteria2 | socks4 | socks4a | socks5) ;;
        *)
            log "Skipping unsupported proxy scheme '$scheme' in subscription for '$section'" "warn"
            continue
            ;;
        esac

        if [ "$scheme" = "vless" ] || [ "$scheme" = "trojan" ]; then
            transport=$(url_get_query_param "$(url_strip_fragment "$line")" "type")
            case "$transport" in
            xhttp | splithttp)
                if ! sing_box_has_feature "tools.decode-link"; then
                    log "Skipping xhttp node in subscription '$section': installed sing-box lacks tools.decode-link" "warn"
                    continue
                fi
                ;;
            esac
        fi

        idx=$((idx + 1))
        tag="${section}-${idx}-out"

        case "$line" in
        *#*)
            raw_frag="${line#*#}"
            name=$(url_decode "$raw_frag" | tr -d '\r\n')
            ;;
        *)
            name=""
            ;;
        esac
        [ -z "$name" ] && name="$tag"

        jq -n -c \
            --argjson index "$idx" \
            --arg tag "$tag" \
            --arg name "$name" \
            --arg link "$line" \
            '{index: $index, tag: $tag, name: $name, link: $link}' >> "$tmp_nodes"
    done < "$links_file"

    if [ "$idx" -eq 0 ]; then
        rm -f "$tmp_nodes" "$tmp_line_json"
        return 1
    fi

    if ! jq -s '{format: "links", nodes: .}' "$tmp_nodes" > "$tmp_line_json" 2> /dev/null; then
        rm -f "$tmp_nodes" "$tmp_line_json"
        return 1
    fi

    rm -f "$tmp_nodes"
    mv "$tmp_line_json" "$output_cache_json"
    return 0
}

subscription_parse_payload() {
    local section="$1"
    local body_file="$2"
    local output_cache_json="$3"
    local udp_over_tcp="${4:-0}"

    [ -s "$body_file" ] || return 1

    local lf_file decoded_file
    lf_file=$(mktemp)
    decoded_file=$(mktemp)
    LC_ALL=C tr -d '\r' < "$body_file" > "$lf_file"

    if _subscription_is_sing_box_json "$lf_file"; then
        if _subscription_parse_sing_box_json "$section" "$lf_file" "$output_cache_json" "$udp_over_tcp"; then
            rm -f "$lf_file" "$decoded_file"
            return 0
        fi
        rm -f "$lf_file" "$decoded_file"
        return 1
    fi

    if _subscription_file_has_proxy_uris "$lf_file"; then
        if _subscription_parse_links_file "$section" "$lf_file" "$output_cache_json"; then
            rm -f "$lf_file" "$decoded_file"
            return 0
        fi
        rm -f "$lf_file" "$decoded_file"
        return 1
    fi

    if _subscription_base64_decode_file "$lf_file" "$decoded_file"; then
        LC_ALL=C tr -d '\r' < "$decoded_file" > "$lf_file"
        if _subscription_is_sing_box_json "$lf_file"; then
            if _subscription_parse_sing_box_json "$section" "$lf_file" "$output_cache_json" "$udp_over_tcp"; then
                rm -f "$lf_file" "$decoded_file"
                return 0
            fi
        elif _subscription_file_has_proxy_uris "$lf_file" && _subscription_parse_links_file "$section" "$lf_file" "$output_cache_json"; then
            rm -f "$lf_file" "$decoded_file"
            return 0
        fi
    fi

    rm -f "$lf_file" "$decoded_file"
    return 1
}

subscription_save_cache() {
    local cache_file="$1"
    local new_cache_file="$2"

    mkdir -p "$SUBSCRIPTION_CACHE_DIR"

    local old_hash="" new_hash=""
    [ -f "$cache_file" ] && old_hash=$(_subscription_md5 < "$cache_file")
    new_hash=$(_subscription_md5 < "$new_cache_file")

    if [ "$old_hash" = "$new_hash" ] && [ -n "$old_hash" ]; then
        rm -f "$new_cache_file"
        return 2
    fi

    mv "$new_cache_file" "$cache_file"
    return 0
}

subscription_write_meta() {
    local section="$1"
    local cache_json="$2"
    local hwid="$3"
    local user_agent="$4"
    local cached_flag="$5"
    local profile_title="${6:-}"
    local userinfo="${7:-}"

    mkdir -p "$SUBSCRIPTION_META_DIR"

    local meta_file="$SUBSCRIPTION_META_DIR/${section}.meta.json"
    local updated_at
    updated_at=$(date '+%Y-%m-%d %H:%M:%S')

    local cached_bool="false"
    [ "$cached_flag" = "true" ] || [ "$cached_flag" = "1" ] && cached_bool="true"

    jq \
        --arg updated_at "$updated_at" \
        --arg hwid "$hwid" \
        --arg user_agent "$user_agent" \
        --argjson cached "$cached_bool" \
        --arg profile_title "$profile_title" \
        --arg userinfo "$userinfo" \
        '{
            updated_at: $updated_at,
            format: .format,
            nodes_count: (.nodes | length),
            cached: $cached,
            hwid: $hwid,
            user_agent: $user_agent,
            profile_title: $profile_title,
            userinfo: $userinfo,
            nodes: (.nodes | map({ key: .tag, value: .name }) | from_entries)
        }' "$cache_json" > "$meta_file"
}

subscription_sync_section() {
    local section="$1"
    local url="$2"
    local custom_hwid="$3"
    local custom_ua="$4"
    local udp_over_tcp="${5:-0}"
    local http_proxy_address="${6:-}"
    local use_cache_only="${7:-0}"

    local hwid user_agent cache_file
    hwid=$(subscription_get_hwid "$custom_hwid")
    user_agent=$(subscription_get_user_agent "$custom_ua")
    cache_file="$SUBSCRIPTION_CACHE_DIR/${section}.json"

    if [ "$use_cache_only" = "1" ] && [ -s "$cache_file" ]; then
        if [ ! -s "$SUBSCRIPTION_META_DIR/${section}.meta.json" ]; then
            subscription_write_meta "$section" "$cache_file" "$hwid" "$user_agent" "true"
        fi
        return 2
    fi

    local body_file headers_file parsed_file
    body_file=$(mktemp)
    headers_file=$(mktemp)
    parsed_file=$(mktemp)

    if subscription_fetch "$url" "$body_file" "$headers_file" "$hwid" "$user_agent" "$http_proxy_address"; then
        if subscription_parse_payload "$section" "$body_file" "$parsed_file" "$udp_over_tcp"; then
            local profile_title userinfo save_status=0
            profile_title=$(_subscription_extract_header "$headers_file" "profile-title")
            userinfo=$(_subscription_extract_header "$headers_file" "subscription-userinfo")

            subscription_save_cache "$cache_file" "$parsed_file"
            save_status=$?

            subscription_write_meta "$section" "$cache_file" "$hwid" "$user_agent" "false" "$profile_title" "$userinfo"
            rm -f "$body_file" "$headers_file"
            return "$save_status"
        else
            log "Failed to parse subscription payload for '$section'" "warn"
        fi
    fi

    rm -f "$body_file" "$headers_file" "$parsed_file"

    if [ -s "$cache_file" ] && jq -e '.nodes | length > 0' "$cache_file" > /dev/null 2>&1; then
        log "Failed to refresh subscription for '$section', using cached copy" "warn"
        subscription_write_meta "$section" "$cache_file" "$hwid" "$user_agent" "true"
        return 3
    fi

    log "Failed to fetch subscription for '$section' and no cached copy exists" "error"
    return 1
}

subscription_apply_outbounds_to_config() {
    local config="$1"
    local section="$2"
    local cache_file="$3"
    local udp_over_tcp="${4:-0}"

    local format
    format=$(jq -r '.format // ""' "$cache_file")

    case "$format" in
    json)
        echo "$config" | jq --slurpfile sub "$cache_file" '.outbounds += ($sub[0].nodes | map(.outbound))'
        ;;
    links)
        local tmp_links idx link updated_config
        tmp_links=$(mktemp)
        jq -r '.nodes[] | "\(.index)\t\(.link)"' "$cache_file" > "$tmp_links"

        while IFS='	' read -r idx link; do
            [ -n "$idx" ] && [ -n "$link" ] || continue
            updated_config=$(sing_box_cf_add_proxy_outbound "$config" "$section-$idx" "$link" "$udp_over_tcp")
            if [ $? -eq 0 ] && [ -n "$updated_config" ]; then
                config="$updated_config"
            else
                log "Failed to add subscription node '$section-$idx' from link, skipping" "warn"
            fi
        done < "$tmp_links"

        rm -f "$tmp_links"
        echo "$config"
        ;;
    *)
        log "Unsupported subscription cache format '$format' for '$section'" "error"
        return 1
        ;;
    esac
}
