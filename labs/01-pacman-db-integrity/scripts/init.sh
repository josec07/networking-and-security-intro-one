#!/usr/bin/env bash
#
# Create the first AIDE baseline for pacman's local database.
#
# Run once on a system you believe is clean, then keep both the database
# and its checksum somewhere off-system.

set -euo pipefail
umask 077

CONF="${AIDE_PACMAN_CONF:-/etc/aide-pacman.conf}"
DB="${AIDE_PACMAN_DB:-/var/lib/aide/aide-pacman.db.gz}"
NEW="${AIDE_PACMAN_NEW:-/var/lib/aide/aide-pacman.db.new.gz}"
SUM="${AIDE_PACMAN_SUM:-/var/lib/aide/aide-pacman.db.sha256}"
LOG_DIR="${AIDE_PACMAN_LOG_DIR:-/var/log/aide}"
AIDE_BIN="${AIDE_BIN:-aide}"

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

[[ ${EUID:-$(id -u)} -eq 0 ]] || die "run this as root (sudo $0)"
[[ -f $CONF ]] || die "configuration not found: $CONF"
command -v "$AIDE_BIN" >/dev/null 2>&1 || die "aide not found; install it first"

if [[ -e $DB ]]; then
    die "$DB already exists; use aide-pacman-accept to replace a baseline"
fi

install -d -m 700 "$(dirname "$DB")" "$LOG_DIR"

echo "==> Checking configuration syntax"
"$AIDE_BIN" --config-check --config "$CONF"

echo "==> Building baseline from /var/lib/pacman/local"
"$AIDE_BIN" --init --config "$CONF"

[[ -s $NEW ]] || die "AIDE did not create $NEW"

mv -- "$NEW" "$DB"
chmod 600 "$DB"
# Store the checksum as a relative filename so the database and checksum
# file can be copied together to another directory or machine.
(
    cd "$(dirname "$DB")"
    sha256sum "$(basename "$DB")"
) >"$SUM"
chmod 600 "$SUM"

cat <<EOF

Baseline created:
  database: $DB
  checksum: $SUM
  sha256:   $(cut -d' ' -f1 "$SUM")

Now copy BOTH files to read-only or off-system storage. Without an
independent copy, an attacker who gets root can replace the database and
hide their changes.

EOF
