# Create an nftables table in the inet family
nft_create_table() {
    local name="$1"

    nft add table inet "$name"
}

# Create a set within a table for storing IPv4 addresses
nft_create_ipv4_set() {
    local table="$1"
    local name="$2"

    nft add set inet "$table" "$name" '{ type ipv4_addr; flags interval; auto-merge; }'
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

nft_add_set_elements_from_file_chunked() (
    local filepath="$1"
    local nft_table_name="$2"
    local nft_set_name="$3"
    local chunk_size="${4:-5000}"
    local octet elements status=0

    # Keep pipefail local to the import so a read error cannot look like an empty list.
    set -o pipefail
    octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
    sed -nE "s#^[[:space:]]*((${octet}[.]){3}${octet}(/(3[0-2]|[12]?[0-9]))?)[[:space:]]*\$#\\1#p" < "$filepath" |
    awk -v size="$chunk_size" '
        BEGIN { if (size !~ /^[1-9][0-9]*$/ || size > 5000) size = 5000 }
        {
            printf "%s%s", (count ? "," : ""), $0
            if (++count == size) {
                print ""
                count = 0
            }
        }
        END { if (count) print "" }
    ' | {
        while IFS= read -r elements; do
            nft_add_set_elements "$nft_table_name" "$nft_set_name" "$elements" || status=1
        done
        exit "$status"
    }
)
