#!/usr/bin/env bash
# Runs real cleans with the release code, on made-up files in a throwaway macOS account. Use it before a release.
#
#   scripts/real-clean-test.sh              build, create the account, clean three times, delete the account
#   scripts/real-clean-test.sh --cleanup    only delete the account, if an interrupted run left it behind
#
# - Asks for an administrator password, because creating and deleting an account needs one.
# - The test runs as that account, and may not write to any other home folder or disk.
# - Without Full Disk Access for the terminal, a few protected folders are listed as not tested.
set -euo pipefail

account=sweepittest
id=701        # main.swift checks for it too
group_id=799
home="/Users/$account"

create_account() {
    if id "$account" >/dev/null 2>&1 || [[ -e "$home" ]]; then
        echo "$account already exists. Remove it with: scripts/real-clean-test.sh --cleanup" >&2
        return 1
    fi
    if dscl . -list /Users UniqueID | awk '{print $2}' | grep -qx "$id" \
        || dscl . -list /Groups PrimaryGroupID | awk '{print $2}' | grep -qx "$group_id"; then
        echo "User ID $id or group ID $group_id is already in use on this Mac." >&2
        return 1
    fi
    trap delete_account EXIT
    dseditgroup -o create -i "$group_id" "$account"
    sysadminctl -addUser "$account" -fullName "Sweepit Test" -UID "$id" -GID "$group_id" -shell /bin/bash \
        -home "$home" -password "$(openssl rand -hex 24)" >/dev/null 2>&1
    dscl . -create "/Users/$account" IsHidden 1
    [[ -d "$home" ]] || createhomedir -c -u "$account" >/dev/null
}

# Removes nothing unless the account has exactly the ID this script gave it.
delete_account() {
    local temporary=""
    if [[ "$(id -u "$account" 2>/dev/null)" == "$id" ]]; then
        temporary="$(dirname "$(sudo -n -H -u "$account" getconf DARWIN_USER_CACHE_DIR)")"
        pkill -u "$id" || true
        sleep 1
        chflags -R nouchg "$home" || true
        sysadminctl -deleteUser "$account" >/dev/null 2>&1 || true
        if [[ -d "$home" && ! -L "$home" && "$(stat -f %u "$home")" == "$id" ]]; then rm -rf "$home"; fi
        # macOS keeps a few empty folders in here that not even root may remove.
        if [[ "$temporary" == /var/folders/*/* && "$(stat -f %u "$temporary")" == "$id" ]]; then
            rm -rf "$temporary" 2>/dev/null || true
        fi
    fi
    if [[ "$(dscl . -read "/Groups/$account" PrimaryGroupID 2>/dev/null)" == "PrimaryGroupID: $group_id" ]]; then
        dseditgroup -o delete "$account" >/dev/null 2>&1 || true
    fi
    if id "$account" >/dev/null 2>&1 || [[ -e "$home" ]]; then
        echo "Could not remove the account $account completely." >&2
        return 1
    fi
    echo "The throwaway account is gone."
}

# Below here, `--as-root` is this script calling itself through sudo.
if [[ "${1:-}" == "--as-root" ]]; then
    [[ $EUID -eq 0 ]] || { echo "Not root." >&2; exit 1; }
    cd /
    if [[ -z "${2:-}" ]]; then
        delete_account
        exit
    fi
    create_account
    # The last matching rule wins.
    sudo -n -H -u "$account" /usr/bin/sandbox-exec -p "(version 1)(allow default)
        (deny file-write* (subpath \"/Users\") (subpath \"/Volumes\"))
        (allow file-write* (subpath \"$home\"))" "$2/real-clean-test" </dev/null
    exit
fi

[[ $EUID -ne 0 ]] || { echo "Run this without sudo; it asks for the password itself." >&2; exit 1; }
root="$(cd "$(dirname "$0")/.." && pwd)"
script="$root/scripts/real-clean-test.sh"
as_root=(sudo)
[[ -t 0 ]] || as_root=(sudo -S -p "")   # the password may be piped in

case "${1:-}" in
    --cleanup) exec "${as_root[@]}" "$script" --as-root ;;
    "") ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
esac

# The same build as scripts/bundle.sh, so nothing is compiled twice.
swift build -c release --package-path "$root" </dev/null
products="$(swift build -c release --package-path "$root" --show-bin-path </dev/null)"

# Outside the home folder, where the throwaway account can read it.
stage="$(mktemp -d /private/tmp/sweepit-real-clean.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
chmod 755 "$stage"
swiftc -O -swift-version 6 -warnings-as-errors -target "$(uname -m)-apple-macos15.0" -I "$products" \
    "$root/scripts/real-clean-test/main.swift" "$products/SweepitCore.o" -o "$stage/real-clean-test"

"${as_root[@]}" "$script" --as-root "$stage"
