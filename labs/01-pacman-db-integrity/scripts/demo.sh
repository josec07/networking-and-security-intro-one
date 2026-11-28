#!/usr/bin/env bash
#
# Safe, disposable demonstration:
#   1. copy a few real pacman database entries into a temporary directory
#   2. build an AIDE baseline for the copy
#   3. simulate an attacker editing package metadata, hiding a file, and
#      deleting an mtree checksum file
#   4. run AIDE and show the tampering
#
# Nothing under /var/lib/pacman is modified.

set -euo pipefail
umask 077

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LAB_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CONFIG_TEMPLATE="$LAB_DIR/aide-pacman.conf"
AIDE_BIN="${AIDE_BIN:-aide}"

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

command -v "$AIDE_BIN" >/dev/null 2>&1 || die "aide not found; install it or set AIDE_BIN=/path/to/aide"
[[ -d /var/lib/pacman/local ]] || die "/var/lib/pacman/local not found (is this an Arch system?)"
[[ -f $CONFIG_TEMPLATE ]] || die "config template not found: $CONFIG_TEMPLATE"

demo="$(mktemp -d "${TMPDIR:-/tmp}/aide-pacman-demo.XXXXXX")"
mkdir -p "$demo/pacman/local" "$demo/db" "$demo/log"

if [[ -f /var/lib/pacman/local/ALPM_DB_VERSION ]]; then
    cp -a /var/lib/pacman/local/ALPM_DB_VERSION "$demo/pacman/local/"
fi

mapfile -t packages < <(
    find /var/lib/pacman/local -mindepth 1 -maxdepth 1 -type d -printf '%f\n' |
        sort |
        head -n 5
)
(( ${#packages[@]} >= 2 )) || die "not enough package entries to run the demo"

for pkg in "${packages[@]}"; do
    cp -a "/var/lib/pacman/local/$pkg" "$demo/pacman/local/"
done

# Reuse the production config, but point every path at the sandbox.
sed \
    -e "s|/var/lib/pacman/local|$demo/pacman/local|g" \
    -e "s|/var/lib/aide|$demo/db|g" \
    -e "s|/var/log/aide|$demo/log|g" \
    "$CONFIG_TEMPLATE" >"$demo/aide.conf"

echo "==> Sandbox: $demo"
echo "==> Building baseline for the copy"
"$AIDE_BIN" --init --config "$demo/aide.conf" >"$demo/init.log"
mv "$demo/db/aide-pacman.db.new.gz" "$demo/db/aide-pacman.db.gz"

victim="${packages[0]}"
spare="${packages[1]}"

echo "==> Simulating tampering in package: $victim"
# 1. Change package metadata.
printf '\n%%DEMO%%\nthis line was not written by pacman\n' >>"$demo/pacman/local/$victim/desc"
# 2. Add a file to the package's file list, as if hiding a backdoor from
#    a naive "which package owns this?" check.
printf 'usr/bin/demo-backdoor\n' >>"$demo/pacman/local/$victim/files"
# 3. Drop a rogue file into the database directory.
printf 'not a real package file\n' >"$demo/pacman/local/$victim/rogue"
# 4. Delete the mtree file that `pacman -Qkk` relies on.
rm -f -- "$demo/pacman/local/$spare/mtree"

echo "==> Running AIDE check"
set +e
"$AIDE_BIN" --check --config "$demo/aide.conf" | tee "$demo/check.log"
rc=${PIPESTATUS[0]}
set -e

if (( rc >= 1 && rc <= 7 )); then
    cat <<EOF

Demo complete: AIDE detected the tampering (exit $rc).

Useful files:
  config:   $demo/aide.conf
  baseline: $demo/db/aide-pacman.db.gz
  report:   $demo/check.log

Inspect them, then remove the sandbox with:
  rm -rf '$demo'

EOF
    exit 0
fi

if (( rc == 0 )); then
    die "AIDE reported no differences; the demo failed"
fi

die "AIDE failed with exit $rc"
