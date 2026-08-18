#!/usr/bin/env bash
# dsh-safe-start rollback: list snapshots and restore one into the DSH profile.
# Usage: ./rollback.sh [-h DSH_HOME] [-p profile] [-b backup_root] [-l|-L|-t target] [-y]
#   -l          list snapshots and exit
#   -L          restore the newest snapshot
#   -t <name>   restore the exact snapshot directory name
#   -y          skip confirmation
# Before restoring, the CURRENT state is snapshotted into a pre-rollback-* dir.
# Zero third-party dependencies (POSIX coreutils + bash only).
set -euo pipefail

usage() {
    echo "usage: $0 [-h DSH_HOME] [-p profile] [-b backup_root] [-l|-L|-t target] [-y]" >&2
    exit "${1:-1}"
}

DSH_HOME="${DSH_HOME:-}"
PROFILE="web"
BACKUP_ROOT=""
LIST=0
TARGET=""
LATEST=0
YES=0

while getopts "h:p:b:lt:Ly" opt; do
    case "$opt" in
        h) DSH_HOME="$OPTARG" ;;
        p) PROFILE="$OPTARG" ;;
        b) BACKUP_ROOT="$OPTARG" ;;
        l) LIST=1 ;;
        t) TARGET="$OPTARG" ;;
        L) LATEST=1 ;;
        y) YES=1 ;;
        *) usage ;;
    esac
done
shift $((OPTIND - 1))
[ -n "${1:-}" ] && DSH_HOME="$1"

# hash_file: prints a SHA-256 hash (sha256sum, fallback shasum for macOS).
hash_file() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    elif command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    else
        echo "unknown"
    fi
}

# ---- resolve DSH home ---------------------------------------------------------
[ -n "$DSH_HOME" ] || { echo "[rollback] ERROR: DSH_HOME not set (env DSH_HOME or -h)" >&2; exit 1; }
[ -d "$DSH_HOME" ] || { echo "[rollback] ERROR: DSH home does not exist: $DSH_HOME" >&2; exit 1; }
PROFILE_DIR="$DSH_HOME/profiles/$PROFILE"
[ -d "$PROFILE_DIR" ] || { echo "[rollback] ERROR: profile dir missing: $PROFILE_DIR" >&2; exit 1; }
[ -n "$BACKUP_ROOT" ] || BACKUP_ROOT="$DSH_HOME/backups/dsh-safe-start"
[ -d "$BACKUP_ROOT" ] || { echo "[rollback] ERROR: no backups under $BACKUP_ROOT; run backup.sh first" >&2; exit 1; }

mapfile -t SNAPSHOTS < <(find "$BACKUP_ROOT" -maxdepth 1 -type d -name 'dsh-safe-start-*' | sort -r)
[ "${#SNAPSHOTS[@]}" -gt 0 ] || { echo "[rollback] ERROR: no dsh-safe-start-* snapshots under $BACKUP_ROOT" >&2; exit 1; }

# ---- list mode ------------------------------------------------------------------
if [ "$LIST" = "1" ]; then
    echo "Available snapshots under $BACKUP_ROOT :"
    for s in "${SNAPSHOTS[@]}"; do
        FCOUNT=$(find "$s" -maxdepth 1 -type f ! -name manifest.txt | wc -l)
        printf '  %s  (%s file(s))\n' "$(basename "$s")" "$FCOUNT"
    done
    exit 0
fi

# ---- select target -----------------------------------------------------------------
TARGET_DIR=""
if [ -n "$TARGET" ]; then
    TARGET_DIR="$BACKUP_ROOT/$TARGET"
    [ -d "$TARGET_DIR" ] || { echo "[rollback] ERROR: snapshot not found: $TARGET" >&2; exit 1; }
elif [ "$LATEST" = "1" ]; then
    TARGET_DIR="${SNAPSHOTS[0]}"
else
    echo "[rollback] ERROR: pass -l (list), -L (latest) or -t <target>" >&2
    echo "[rollback] available snapshots:" >&2
    for s in "${SNAPSHOTS[@]}"; do echo "  $(basename "$s")" >&2; done
    exit 1
fi

# ---- pre-restore safety backup of the CURRENT state --------------------------------
TS=$(date +%Y%m%d-%H%M%S)
PRE_DIR="$BACKUP_ROOT/pre-rollback-$TS"
N=1
while [ -d "$PRE_DIR" ]; do
    PRE_DIR="$BACKUP_ROOT/pre-rollback-$TS-$N"
    N=$((N + 1))
done
mkdir -p "$PRE_DIR"
PRECOUNT=0
while IFS= read -r f; do
    NAME=$(basename "$f")
    [ "$NAME" = "manifest.txt" ] && continue
    SRC="$PROFILE_DIR/$NAME"
    if [ -f "$SRC" ]; then
        cp "$SRC" "$PRE_DIR/$NAME"
        PRECOUNT=$((PRECOUNT + 1))
    fi
done < <(find "$TARGET_DIR" -maxdepth 1 -type f)
echo "[rollback] current state snapshotted: $PRE_DIR ($PRECOUNT file(s))"

# ---- confirm ---------------------------------------------------------------------------
if [ "$YES" != "1" ]; then
    read -r -p "Restore snapshot '$(basename "$TARGET_DIR")' into $PROFILE_DIR ? [y/N] " ANSWER
    case "$ANSWER" in
        y|Y) ;;
        *) echo "[rollback] aborted by user; current state safe in $PRE_DIR"; exit 0 ;;
    esac
fi

# ---- restore -----------------------------------------------------------------------------
RESTORED=0
while IFS= read -r f; do
    NAME=$(basename "$f")
    [ "$NAME" = "manifest.txt" ] && continue
    cp -f "$f" "$PROFILE_DIR/$NAME"
    echo "[rollback] restored: $NAME"
    RESTORED=$((RESTORED + 1))
done < <(find "$TARGET_DIR" -maxdepth 1 -type f)
[ "$RESTORED" -gt 0 ] || { echo "[rollback] ERROR: snapshot contains no files to restore" >&2; exit 1; }

# ---- verify against manifest hashes -------------------------------------------------------
MANIFEST="$TARGET_DIR/manifest.txt"
if [ -f "$MANIFEST" ]; then
    while IFS=$'\t' read -r name expected; do
        case "$name" in
            profile|created|"") continue ;;
        esac
        CURRENT="$PROFILE_DIR/$name"
        if [ -f "$CURRENT" ]; then
            ACTUAL=$(hash_file "$CURRENT")
            if [ "$ACTUAL" = "$expected" ]; then
                echo "[rollback] verified: $name"
            else
                echo "[rollback] WARNING: hash mismatch for $name (changed since snapshot)" >&2
            fi
        fi
    done < "$MANIFEST"
fi

echo "[rollback] restore complete from $(basename "$TARGET_DIR")"
echo "[rollback] Next: run --dump-config to verify, then ask the user to restart."
exit 0
