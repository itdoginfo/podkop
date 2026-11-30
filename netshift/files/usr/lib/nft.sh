# shellcheck shell=ash
# Create an nftables table in the inet family
nft_create_table() {
    local name="$1"

    nft add table inet "$name"
}

# Delete an nftables inet table if it exists (idempotent, fail-open).
# create_nft_rules rebuilds the whole table from scratch, so it MUST start from
# a clean slate: `nft add table` is idempotent but `nft add rule`/`nft add
# chain` only ever APPEND. Without this flush, a table left behind by a previous
# start that was not cleanly stopped (a procd respawn, an in-place package
# upgrade, or a crash) keeps its stale rules and the freshly-added rules pile on
# top of them. In particular a stale mark-EVERYTHING rule (from global_proxy or
# an older mark-all build) would sit at the top of the prerouting chain and mark
# all traffic before the new destination-selective rules are ever evaluated,
# silently re-introducing the "everything proxied / 100% CPU" regression.
nft_delete_table() {
    local name="$1"

    if nft list table inet "$name" > /dev/null 2>&1; then
        nft delete table inet "$name" 2>/dev/null
    fi
}

# The policy route sends TProxy packets to local input with their original
# destination. fw4 must accept them before jumping to a zone's input policy.
# Replace only our live rule and persist it for fw4 reloads without reloading
# the firewall ourselves. An empty interface list removes the rule.
nft_fw4_tproxy_input() (
    local devices="" device rule="" current handles handle
    local dir="${NFT_FW4_TPROXY_RULE%/*}" candidate=""

    [ -r "$NFT_FW4_TPROXY_INCLUDE" ] && command -v fw4 >/dev/null 2>&1 || exit 0
    if [ "$(uci -q get 'firewall.@defaults[0].auto_includes')" != 0 ]; then
        for device in $1; do
            case "$device" in
                *[!A-Za-z0-9_.:@-]*) continue ;;
            esac
            devices="${devices:+$devices, }\"$device\""
        done
    fi
    if [ -n "$devices" ]; then
        rule="iifname { $devices } meta mark & $NFT_FAKEIP_MARK == $NFT_FAKEIP_MARK meta l4proto { tcp, udp } fib daddr type != local counter accept comment \"$NFT_FW4_TPROXY_COMMENT\""
    fi

    # Use the same lock as fw4 start/reload so a reload cannot slip between
    # the live update and the change to the runtime include.
    mkdir -p "$dir" || exit 1
    flock -x 9 || exit 1
    if [ -n "$rule" ]; then
        candidate="$(mktemp "$dir/input.XXXXXX")" || exit 1
        trap 'rm -f "$candidate"' EXIT
        printf '%s\n' "$rule" > "$candidate" || exit 1
    fi

    if current="$(nft -a -j list chain inet fw4 input 2>/dev/null)"; then
        handles="$(printf '%s' "$current" | jq -r --arg comment "$NFT_FW4_TPROXY_COMMENT" \
            '.nftables[] | .rule? | select(.comment == $comment) | .handle')" || exit 1
        if [ -n "$handles$rule" ]; then
            {
                for handle in $handles; do
                    printf 'delete rule inet fw4 input handle %s\n' "$handle"
                done
                [ -z "$rule" ] || printf 'insert rule inet fw4 input %s\n' "$rule"
            } | nft -f - || exit 1
        fi
    fi

    if [ -n "$candidate" ]; then
        mv -f "$candidate" "$NFT_FW4_TPROXY_RULE"
    else
        rm -f "$NFT_FW4_TPROXY_RULE"
    fi
) 9>"$NFT_FW4_LOCK"

# Create a set within a table for storing IPv4 addresses
nft_create_ipv4_set() {
    local table="$1"
    local name="$2"

    nft add set inet "$table" "$name" '{ type ipv4_addr; flags interval; auto-merge; }'
}

nft_create_ipv6_set() {
    local table="$1"
    local name="$2"

    nft add set inet "$table" "$name" '{ type ipv6_addr; flags interval; auto-merge; }'
}

nft_create_ifname_set() {
    local table="$1"
    local name="$2"

    nft add set inet "$table" "$name" '{ type ifname; flags interval; }'
}

# Add one or more elements to a set
nft_add_set_elements() {
    local table="$1"
    local set="$2"
    local elements="$3"

    nft add element inet "$table" "$set" "{ $elements }"
}

nft_add_set_elements_from_file_chunked() {
    local filepath="$1"
    local nft_table_name="$2"
    local nft_set_name="$3"
    local chunk_size="${4:-5000}"

    local array count
    count=0
    while IFS= read -r line; do
        line=$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')

        [ -z "$line" ] && continue

        if ! is_ipv4 "$line" && ! is_ipv4_cidr "$line"; then
            log "'$line' is not IPv4 or IPv4 CIDR" "debug"
            continue
        fi

        if [ -z "$array" ]; then
            array="$line"
        else
            array="$array,$line"
        fi

        count=$((count + 1))

        if [ "$count" = "$chunk_size" ]; then
            log "Adding $count elements to nft set $nft_set_name" "debug"
            nft_add_set_elements "$nft_table_name" "$nft_set_name" "$array"
            array=""
            count=0
        fi
    done < "$filepath"

    if [ -n "$array" ]; then
        log "Adding $count elements to nft set $nft_set_name" "debug"
        nft_add_set_elements "$nft_table_name" "$nft_set_name" "$array"
    fi
}

# IPv6 counterpart of nft_add_set_elements_from_file_chunked. Adds only the
# IPv6 / IPv6-CIDR lines from the file into an ipv6_addr set. A line is treated
# as IPv6 when it contains a ':' (after trimming); anything else (IPv4, blank,
# comment) is skipped. Fail-open: a malformed line is simply not added, so the
# corresponding traffic goes direct rather than blackholing.
nft_add_set_elements_from_file_chunked_v6() {
    local filepath="$1"
    local nft_table_name="$2"
    local nft_set_name="$3"
    local chunk_size="${4:-5000}"

    local array count
    count=0
    while IFS= read -r line; do
        line=$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')

        [ -z "$line" ] && continue

        case "$line" in
        *:*) ;;
        *)
            log "'$line' is not IPv6 or IPv6 CIDR" "debug"
            continue
            ;;
        esac

        if [ -z "$array" ]; then
            array="$line"
        else
            array="$array,$line"
        fi

        count=$((count + 1))

        if [ "$count" = "$chunk_size" ]; then
            log "Adding $count elements to nft set $nft_set_name" "debug"
            nft_add_set_elements "$nft_table_name" "$nft_set_name" "$array"
            array=""
            count=0
        fi
    done < "$filepath"

    if [ -n "$array" ]; then
        log "Adding $count elements to nft set $nft_set_name" "debug"
        nft_add_set_elements "$nft_table_name" "$nft_set_name" "$array"
    fi
}

# task-034 / router-originated OUTPUT marking fix: emit the destination-selective marking rules for ONE
# chain. The prerouting (`mangle`) chain and the local-output (`mangle_output`)
# chain must apply the exact same model, so both are fed by this single
# generator — letting them drift apart is what black-holed router-originated
# traffic (the router's own dnsmasq receives FakeIP answers for proxied
# domains, but nothing marked those connections for tproxy).
#
# $1 = chain name (`mangle` or `mangle_output`)
# $2 = 1 when a global_proxy section is active -> mark ALL tcp/udp; else 0
# $3 = 1 when block_doh is enabled -> also mark the DoH resolver CIDRs; else 0
# rest = optional match qualifier tokens (`iifname "@<set>"` for the LAN
#        prerouting chain, none for router-originated OUTPUT traffic)
nft_add_selective_marking_rules() {
    local chain="$1"
    local mark_all="$2"
    local block_doh="$3"
    shift 3

    # Bypass: destinations of exclusion sections with bypass_singbox leave the
    # packet unmarked, so it never reaches sing-box (even under global proxy, where
    # everything else is marked). Before every marking rule below on purpose: an
    # excluded destination wins, exactly as the exclusion route rule does inside
    # sing-box. Only when create_nft_rules built the sets (NFT_BYPASS_ACTIVE).
    if [ "${NFT_BYPASS_ACTIVE:-0}" = "1" ]; then
        nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" ip daddr "@$NFT_BYPASS_SET_NAME" return
        if netshift_ipv6_enabled; then
            nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" ip6 daddr "@$NFT_BYPASS_SET_NAME_V6" return
        fi
    fi

    if [ "$mark_all" = "1" ]; then
        nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" meta l4proto tcp meta mark set "$NFT_FAKEIP_MARK" counter
        nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" meta l4proto udp meta mark set "$NFT_FAKEIP_MARK" counter
        return 0
    fi

    # Destination-selective: proxied subnets (union set) and the FakeIP range
    # (proxied DOMAINS resolve to FakeIPs via the dns-in inbound, so marking the
    # FakeIP range carries domain routing in).
    nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" ip daddr "@$NFT_COMMON_SET_NAME" meta mark set "$NFT_FAKEIP_MARK" counter
    nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" ip daddr "$SB_FAKEIP_INET4_RANGE" meta mark set "$NFT_FAKEIP_MARK" counter
    if netshift_ipv6_enabled; then
        nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" ip6 daddr "@$NFT_COMMON_SET_NAME_V6" meta mark set "$NFT_FAKEIP_MARK" counter
        nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" ip6 daddr "$SB_FAKEIP_INET6_RANGE" meta mark set "$NFT_FAKEIP_MARK" counter
    fi

    # DoH-block CIDRs (when enabled): force well-known DoH/DoT/DoQ resolver
    # ports (443, 853) into sing-box so the route-level DoH reject rule can
    # drop them, without intercepting plain DNS on port 53 (such as dnsmasq
    # dns_forward to 77.88.8.8/77.88.8.1/1.1.1.1/8.8.8.8) or ICMP.
    if [ "$block_doh" = "1" ]; then
        local doh_cidr doh_ports="${DOH_BLOCK_PORTS_NFT:-443, 853}"
        for doh_cidr in $DOH_BLOCK_IPV4_CIDRS; do
            nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" ip daddr "$doh_cidr" meta l4proto "{ tcp, udp }" th dport "{ $doh_ports }" meta mark set "$NFT_FAKEIP_MARK" counter
        done
        if netshift_ipv6_enabled; then
            for doh_cidr in $DOH_BLOCK_IPV6_CIDRS; do
                nft add rule inet "$NFT_TABLE_NAME" "$chain" "$@" ip6 daddr "$doh_cidr" meta l4proto "{ tcp, udp }" th dport "{ $doh_ports }" meta mark set "$NFT_FAKEIP_MARK" counter
            done
        fi
    fi
}

# The pairs "<tcp|udp> <LAN address> <port>" that the router forwards into the LAN: the redirects
# of /etc/config/firewall and the leases of miniupnpd. `ct status dnat` covers only the sessions
# that came in from the WAN; a session the LAN host opened first, from the forwarded port
# (STUN, hole punching, the answers of a game lobby), has no such flag and would be taken by
# tproxy and sent out with another address.
nft_dnat_pairs() {
    local lease_file

    uci -q show firewall 2> /dev/null | awk '
        function valid_ipv4(value, octets, count, i) {
            count = split(value, octets, /\./)
            if (count != 4) return 0
            for (i = 1; i <= 4; i++) {
                if (octets[i] !~ /^[0-9]+$/ || octets[i] + 0 > 255) return 0
            }
            return 1
        }
        {
            eq = index($0, "=")
            key = substr($0, 1, eq - 1)
            val = substr($0, eq + 1)
            gsub(/\047/, "", val)
            n = split(key, key_parts, "[.]")
            if (n == 2 && val == "redirect") { order[++count] = key_parts[2]; next }
            if (n == 3) opt[key_parts[2], key_parts[3]] = val
        }
        END {
            for (i = 1; i <= count; i++) {
                s = order[i]
                target = opt[s, "target"]
                if (target != "" && target != "DNAT") continue
                en = opt[s, "enabled"]
                if (en == "0" || en == "no" || en == "off" || en == "false" || en == "disabled") continue
                addr = opt[s, "dest_ip"]
                portspec = opt[s, "dest_port"]
                if (portspec == "") portspec = opt[s, "src_dport"]
                if (addr == "" || portspec == "") {
                    print "forwarded-port redirect " s " has no address or port" > "/dev/stderr"
                    continue
                }
                proto = opt[s, "proto"]
                if (proto == "" || proto == "tcpudp" || proto == "all") proto = "tcp udp"
                na = split(addr, addrs, /[[:space:]]+/)
                np = split(portspec, porttoks, /[[:space:]]+/)
                kp = split(proto, ps, /[[:space:]]+/)
                for (a = 1; a <= na; a++) {
                    if (!valid_ipv4(addrs[a])) {
                        print "forwarded-port redirect " s " address is not ipv4: " addrs[a] > "/dev/stderr"
                        continue
                    }
                    for (p = 1; p <= np; p++) {
                        spec = porttoks[p]
                        gsub(/:/, "-", spec)
                        m = split(spec, r, "-")
                        lo = r[1] + 0
                        hi = (m > 1) ? r[2] + 0 : lo
                        if (lo < 1 || hi > 65535 || hi < lo) {
                            print "forwarded-port redirect " s " port is not usable: " spec > "/dev/stderr"
                            continue
                        }
                        if (hi - lo > 1023) {
                            print "forwarded-port redirect " s " port range is wider than 1024: " spec > "/dev/stderr"
                            continue
                        }
                        for (j = 1; j <= kp; j++) {
                            if (ps[j] != "tcp" && ps[j] != "udp") continue
                            for (q = lo; q <= hi; q++) print ps[j], addrs[a], q
                        }
                    }
                }
            }
        }'

    for lease_file in $NFT_UPNP_LEASE_FILES; do
        [ -r "$lease_file" ] || continue
        # PROTO:external port:LAN address:LAN port:expiry:description
        awk -F: '
            { proto = tolower($1) }
            (proto == "tcp" || proto == "udp") && $3 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $4 + 0 >= 1 && $4 + 0 <= 65535 {
                print proto, $3, $4 + 0
            }' "$lease_file"
    done
}

nft_create_dnat_sets() {
    local table="$1"
    local name

    for name in "$NFT_DNAT_TCP_SET_NAME" "$NFT_DNAT_UDP_SET_NAME"; do
        if ! nft add set inet "$table" "$name" '{ type ipv4_addr . inet_service; }'; then
            log "Could not create forwarded-port set $name" "error"
            return 1
        fi
    done
}

# Cheap fingerprint of the inputs (firewall redirects and UPnP leases), before any
# port range is expanded. The monitor compares this and skips the parse when nothing
# changed. Lines are sorted so a lease file rewritten in another order does not refill.
nft_dnat_fingerprint() {
    local lease_file

    uci -q show firewall 2> /dev/null
    for lease_file in $NFT_UPNP_LEASE_FILES; do
        [ -r "$lease_file" ] || continue
        printf '\n'
        cat "$lease_file"
    done
}

# One `flush` plus chunked `add element` lines for a set of "address . port" pairs.
# $1 script, $2 set name, $3 file with one "addr . port" per line.
_nft_dnat_script_adds() {
    local script="$1"
    local table="$2"
    local setname="$3"
    local elems="$4"
    local line chunk="" n=0

    printf 'flush set inet %s %s\n' "$table" "$setname" >> "$script"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if [ -z "$chunk" ]; then
            chunk="$line"
        else
            chunk="$chunk, $line"
        fi
        n=$((n + 1))
        if [ "$n" -eq 500 ]; then
            printf 'add element inet %s %s { %s }\n' "$table" "$setname" "$chunk" >> "$script"
            chunk=""
            n=0
        fi
    done < "$elems"
    if [ -n "$chunk" ]; then
        printf 'add element inet %s %s { %s }\n' "$table" "$setname" "$chunk" >> "$script"
    fi
}

# Makes the two sets hold the pairs of nft_dnat_pairs. Does nothing when the firewall
# and the lease files have not changed since the last run, unless called with "force".
# Flush and refill are one nft transaction, so a failed update does not leave the sets empty.
nft_sync_dnat_sets() {
    local force="${1:-}"
    local pairs sum proto addr port
    local tcpf udpf script warnf

    nft -t list set inet "$NFT_TABLE_NAME" "$NFT_DNAT_TCP_SET_NAME" > /dev/null 2>&1 || {
        log "Forwarded-port TCP set is missing" "error"
        return 1
    }
    nft -t list set inet "$NFT_TABLE_NAME" "$NFT_DNAT_UDP_SET_NAME" > /dev/null 2>&1 || {
        log "Forwarded-port UDP set is missing" "error"
        return 1
    }

    sum="$(nft_dnat_fingerprint | sort | md5sum | cut -d' ' -f1)"
    case "$sum" in
    ???????????????????????????????? )
        case "$sum" in *[!0123456789abcdefABCDEF]*) sum="" ;; esac
        ;;
    *) sum="" ;;
    esac
    if [ -z "$sum" ]; then
        log "Could not fingerprint forwarded-port inputs; refreshing sets without a cache" "warn"
        force=force
    fi
    if [ "$force" != "force" ] && [ "$sum" = "$(cat "$NFT_DNAT_SUM_FILE" 2> /dev/null)" ]; then
        return 0
    fi

    warnf="$(mktemp)" || return 1
    pairs="$(nft_dnat_pairs 2> "$warnf" | awk '!seen[$0]++')"
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        log "$line" "warn"
    done < "$warnf"
    rm -f "$warnf"

    tcpf="$(mktemp)" || { rm -f "$warnf"; return 1; }
    udpf="$(mktemp)" || { rm -f "$warnf" "$tcpf"; return 1; }
    script="$(mktemp)" || { rm -f "$warnf" "$tcpf" "$udpf"; return 1; }
    : > "$script"
    while read -r proto addr port; do
        [ -n "$port" ] || continue
        if [ "$proto" = "tcp" ]; then
            printf '%s . %s\n' "$addr" "$port" >> "$tcpf"
        else
            printf '%s . %s\n' "$addr" "$port" >> "$udpf"
        fi
    done << EOF
$pairs
EOF
    _nft_dnat_script_adds "$script" "$NFT_TABLE_NAME" "$NFT_DNAT_TCP_SET_NAME" "$tcpf"
    _nft_dnat_script_adds "$script" "$NFT_TABLE_NAME" "$NFT_DNAT_UDP_SET_NAME" "$udpf"
    if nft -t list table inet "$NFT_GUARD_TABLE_NAME" >/dev/null 2>&1 &&
        nft -t list set inet "$NFT_GUARD_TABLE_NAME" "$NFT_GUARD_DNAT_TCP_SET_NAME" >/dev/null 2>&1 &&
        nft -t list set inet "$NFT_GUARD_TABLE_NAME" "$NFT_GUARD_DNAT_UDP_SET_NAME" >/dev/null 2>&1; then
        _nft_dnat_script_adds "$script" "$NFT_GUARD_TABLE_NAME" "$NFT_GUARD_DNAT_TCP_SET_NAME" "$tcpf"
        _nft_dnat_script_adds "$script" "$NFT_GUARD_TABLE_NAME" "$NFT_GUARD_DNAT_UDP_SET_NAME" "$udpf"
    fi
    if ! nft -f "$script"; then
        log "Could not update forwarded-port sets" "error"
        rm -f "$tcpf" "$udpf" "$script" "$warnf"
        return 1
    fi
    rm -f "$tcpf" "$udpf" "$script"
    if [ -n "$sum" ] && ! printf '%s' "$sum" > "$NFT_DNAT_SUM_FILE"; then
        log "Could not save forwarded-port input fingerprint" "error"
    fi
}
