#!/usr/bin/env bash
#
# Verify the AIDE database itself, then compare /var/lib/pacman/local
# against the baseline.
#
# Exit status is AIDE's status:
#   0          no differences
#   1          added entries
#   2          removed entries
#   4          changed entries
#   1-7        any combination of the above
#   14 and up  AIDE or configuration error

set -euo pipefail
umask 077

CONF="${AIDE_PACMAN_CONF:-/etc/aide-pacman.conf}"
DB="${AIDE_PACMAN_DB:-/var/lib/aide/aide-pacman.db.gz}"
SUM="${AIDE_PACMAN_SUM:-/var/lib/aide/aide-pacman.db.sha256}"
AIDE_BIN="${AIDE_BIN:-aide}"

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

[[ ${EUID:-$(id -u)} -eq 0 ]] || die "run this as root (sudo $0)"
[[ -f $CONF ]] || die "configuration not found: $CONF"
[[ -f $DB ]] || die "baseline not found: $DB (run aide-pacman-init first)"
command -v "$AIDE_BIN" >/dev/null 2>&1 || die "aide not found"

# Detect someone replacing the baseline with a database that matches a
# tampered filesystem. This only works if the checksum is also trusted.
if [[ -f $SUM ]]; then
    if ! (cd "$(dirname "$DB")" && sha256sum --check --status "$SUM"); then
        echo "error: AIDE database checksum mismatch" >&2
        (cd "$(dirname "$DB")" && sha256sum --check "$SUM") >&2 || true
        exit 24
    fi
else
    echo "warning: $SUM is missing; cannot verify the AIDE database itself" >&2
fi

set +e
"$AIDE_BIN" --check --config "$CONF"
rc=$?
set -e

case "$rc" in
    0)
        echo "AIDE: clean - pacman database matches the baseline."
        ;;
    1|2|3|4|5|6|7)
        echo "AIDE: differences found (exit $rc). Review the report before doing anything else."
        ;;
    *)
        echo "AIDE: error (exit $rc). The check did not complete correctly." >&2
        ;;
esac

exit "$rc"
