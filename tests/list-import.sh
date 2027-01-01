#!/bin/ash
# Run with BusyBox ash and jq on OpenWrt. No network or nft privileges required.
set -e
cd "$(dirname "$0")/../podkop/files/usr"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export TMPDIR="$work/tmp"
mkdir "$TMPDIR"

. /lib/functions.sh
. ./lib/helpers.sh
. ./lib/nft.sh
. ./lib/rulesets.sh
# Load the CLI functions without reading the router configuration or running a command.
sed -n '/^check_requirements() {/,/^case "\$1" in$/{ /^case /!p; }' bin/podkop > "$work/functions"
. "$work/functions"
cd "$work"
log() { :; }
echolog() { echo "$1" >> messages; }
get_service_proxy_address() { :; }
nslookup() { :; }
curl() { :; }
download_to_file() { echo 192.0.2.1 > "$2"; }
printf '192.0.2.1\n192.0.2.2\n192.0.2.3\n' > addresses
echo '{"version":3,"rules":[]}' > original

batches() (
    nft() { echo "$6" >> calls; [ "$6" != '{ 192.0.2.2 }' ]; }
    if nft_add_set_elements_from_file_chunked addresses bench test 1; then exit 1; fi
    [ "$(wc -l < calls)" -eq 3 ]
    grep -qxF '{ 192.0.2.3 }' calls
)

update() (
    NFT_TABLE_NAME=bench
    NFT_COMMON_SET_NAME=test
    config section test
    list community_lists twitter
    list community_lists meta
    nft() { echo called >> attempts; [ "$(wc -l < attempts)" -gt 1 ]; }
    if list_update; then exit 1; fi
    [ "$(wc -l < attempts)" -eq 2 ]
    grep -q 'Lists update failed' messages
    list_update
    grep -q 'Lists update completed successfully' messages
)

no_temp_file() (
    mktemp() { return 1; }
    cp original result
    if import_plain_subnet_list_to_local_source_ruleset_chunked addresses result; then exit 1; fi
    if patch_source_ruleset_rules_from_file result ip_cidr addresses; then exit 1; fi
    cmp original result
)

full_disk() (
    awk 'BEGIN {for (i=0;i<5000;i++) print "example.org"}' > domains
    if filter_plain_list_file domains domains /dev/full; then exit 1; fi
    : > empty
    filter_plain_list_file empty domains filtered
    [ ! -s filtered ]
)

short_write() (
    cp original result
    # Simulate awk returning success after writing only the first valid line.
    awk() {
        command awk "$@" || return 1
        for arg in "$@"; do
            case "$arg" in
            out=*) printf '192.0.2.1\n' > "${arg#out=}" ;;
            esac
        done
    }
    if import_plain_subnet_list_to_local_source_ruleset_chunked addresses result; then exit 1; fi
    cmp original result
)

remote_lists() (
    NFT_TABLE_NAME=bench
    NFT_COMMON_SET_NAME=test
    TMP_RULESET_FOLDER="$work"
    cp original test-remote-subnets-ruleset.json
    nft() { echo called >> remote_calls; return 1; }
    download_to_file() {
        case "$1" in
        *.txt) echo 192.0.2.1 > "$2" ;;
        *) echo '{"rules":[{"ip_cidr":["192.0.2.1"]}]}' > "$2" ;;
        esac
    }
    decompile_binary_ruleset() { cp "$1" "$2"; }
    for ext in txt json srs; do
        if import_subnets_from_remote_subnet_list_handler "example.$ext" test; then exit 1; fi
    done
    [ "$(wc -l < remote_calls)" -eq 3 ]
)

failed=0
for test_case in batches update remote_lists no_temp_file full_disk short_write; do
    set +e
    (set -e; "$test_case")
    rc=$?
    set -e
    if [ "$rc" -eq 0 ] && [ -z "$(ls -A "$TMPDIR")" ]; then
        echo "PASS $test_case"
    else
        echo "FAIL $test_case"
        failed=1
    fi
done
exit "$failed"
