#!/usr/bin/env bash
#
# Review the current diff and, only after you confirm it, replace the
# baseline. This is the step to run after a legitimate pacman upgrade.
#
# The old database is archived so a bad "accept" can be investigated and
# rolled back.

set -euo pipefail
umask 077

CONF="${AIDE_PACMAN_CONF:-/etc/aide-pacman.conf}"
DB="${AIDE_PACMAN_DB:-/var/lib/aide/aide-pacman.db.gz}"
NEW="${AIDE_PACMAN_NEW:-/var/lib/aide/aide-pacman.db.new.gz}"
SUM="${AIDE_PACMAN_SUM:-/var/lib/aide/aide-pacman.db.sha256}"
ARCHIVE="${AIDE_PACMAN_ARCHIVE:-/var/lib/aide/archive}"
LOG_DIR="${AIDE_PACMAN_LOG_DIR:-/var/log/aide}"
AIDE_BIN="${AIDE_BIN:-aide}"

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

[[ ${EUID:-$(id -u)} -eq 0 ]] || die "run this as root (sudo $0)"
[[ -f $CONF ]] || die "configuration not found: $CONF"
[[ -f $DB ]] || die "baseline not found: $DB (run aide-pacman-init first)"
command -v "$AIDE_BIN" >/dev/null 2>&1 || die "aide not found"

if [[ -f $SUM ]]; then
    if ! (cd "$(dirname "$DB")" && sha256sum --check --status "$SUM"); then
        echo "error: AIDE database checksum mismatch" >&2
        (cd "$(dirname "$DB")" && sha256sum --check "$SUM") >&2 || true
        exit 24
    fi
else
    echo "warning: $SUM is missing; cannot verify the AIDE database itself" >&2
fi

timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
install -d -m 700 "$ARCHIVE" "$LOG_DIR"
report="$LOG_DIR/accept-$timestamp.log"

echo "==> Current diff"
set +e
"$AIDE_BIN" --check --config "$CONF" 2>&1 | tee "$report"
rc=${PIPESTATUS[0]}
set -e

if (( rc > 7 )); then
    die "AIDE failed with exit $rc; baseline was not changed"
fi

if (( rc == 0 )); then
    echo "No differences. The baseline is already current."
    exit 0
fi

cat <<EOF

Diff saved to: $report

Before accepting, verify that every change is explained by:
  * a pacman transaction in /var/log/pacman.log, or
  * a deliberate change you made yourself.

If anything is unexplained, STOP. Do not update the baseline. Investigate
the package entry that changed and check the installed files with
`pacman -Qkk <package>`.

EOF

read -r -p "Type ACCEPT to replace the baseline: " answer
[[ $answer == ACCEPT ]] || die "aborted; baseline unchanged"

echo "==> Archiving old baseline"
cp -a "$DB" "$ARCHIVE/aide-pacman.db.gz.$timestamp"
(
    cd "$ARCHIVE"
    sha256sum "aide-pacman.db.gz.$timestamp"
) >"$ARCHIVE/aide-pacman.db.sha256.$timestamp"
cp -a "$report" "$ARCHIVE/accept-$timestamp.log"

echo "==> Writing new baseline"
set +e
"$AIDE_BIN" --update --config "$CONF" 2>&1 | tee "$ARCHIVE/update-$timestamp.log"
rc=${PIPESTATUS[0]}
set -e
(( rc <= 7 )) || die "AIDE --update failed with exit $rc; old baseline is still in place"

[[ -s $NEW ]] || die "AIDE did not create $NEW; old baseline is still in place"
gzip -t "$NEW" || die "new database is not a valid gzip file; old baseline is still in place"

install -m 600 "$NEW" "$DB"
rm -f -- "$NEW"
(
    cd "$(dirname "$DB")"
    sha256sum "$(basename "$DB")"
) >"$SUM"
chmod 600 "$SUM"

cat <<EOF

Baseline updated.
  archived database: $ARCHIVE/aide-pacman.db.gz.$timestamp
  archived diff:     $ARCHIVE/accept-$timestamp.log
  new sha256:        $(cut -d' ' -f1 "$SUM")

Copy the new database and checksum off-system again. The archived copy is
only for local rollback/forensics, not for tamper evidence.

EOF
