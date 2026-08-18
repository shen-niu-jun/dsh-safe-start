#!/usr/bin/env bash
# dsh-safe-start backup: snapshot DSH profile config files into a timestamped dir.
# Usage: ./backup.sh [-h DSH_HOME] [-p profile] [-b backup_root] [-f files] [-k keep_count]
# Zero third-party dependencies (POSIX coreutils + bash only).
set -euo pipefail

usage() {
    echo "usage: $0 [-h DSH_HOME] [-p profile] [-b backup_root] [-f files] [-k keep_count]" >&2
    exit "${1:-1}"
}

DSH_HOME="${DSH_HOME:-}"
PROFILE="web"
BACKUP_ROOT=""
FILES="package.json,pnpm-workspace.yaml,cordis.patch.yml"
KEEP=0

while getopts "h:p:b:f:k:" opt; do
    case "$opt" in
        h) DSH_HOME="$OPTARG" ;;
        p) PROFILE="$OPTARG" ;;
        b) BACKUP_ROOT="$OPTARG" ;;
        f) FILES="$OPTARG" ;;
        k) KEEP="$OPTARG" ;;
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
[ -n "$DSH_HOME" ] || { echo "[backup] ERROR: DSH_HOME not set (env DSH_HOME or -h)" >&2; exit 1; }
[ -d "$DSH_HOME" ] || { echo "[backup] ERROR: DSH home does not exist: $DSH_HOME" >&2; exit 1; }
PROFILE_DIR="$DSH_HOME/profiles/$PROFILE"
[ -d "$PROFILE_DIR" ] || { echo "[backup] ERROR: profile dir missing: $PROFILE_DIR" >&2; exit 1; }
[ -n "$BACKUP_ROOT" ] || BACKUP_ROOT="$DSH_HOME/backups/dsh-safe-start"
mkdir -p "$BACKUP_ROOT"

# ---- create the timestamped snapshot -----------------------------------------
# Milliseconds may be unavailable (macOS date); use a uniqueness loop instead so
# two runs within the same second never overwrite each other.
TS=$(date +%Y%m%d-%H%M%S)
BACKUP_DIR="$BACKUP_ROOT/dsh-safe-start-$TS"
N=1
while [ -d "$BACKUP_DIR" ]; do
    BACKUP_DIR="$BACKUP_ROOT/dsh-safe-start-$TS-$N"
    N=$((N + 1))
done
mkdir -p "$BACKUP_DIR"
MANIFEST="$BACKUP_DIR/manifest.txt"
: > "$MANIFEST"

COPIED=0
IFS=',' read -r -a NAMES <<< "$FILES"
for name in "${NAMES[@]}"; do
    [ -n "$name" ] || continue
    SRC="$PROFILE_DIR/$name"
    if [ ! -f "$SRC" ]; then
        echo "[backup] skip (not present): $name"
        continue
    fi
    cp "$SRC" "$BACKUP_DIR/$name"
    printf '%s\t%s\n' "$name" "$(hash_file "$SRC")" >> "$MANIFEST"
    COPIED=$((COPIED + 1))
done
printf 'profile\t%s\n' "$PROFILE_DIR" >> "$MANIFEST"
printf 'created\t%s\n' "$(date -Is)" >> "$MANIFEST"

if [ "$COPIED" -eq 0 ]; then
    echo "[backup] ERROR: no matching files under $PROFILE_DIR (FILES=$FILES)" >&2
    rm -rf "$BACKUP_DIR"
    exit 1
fi
echo "[backup] snapshot created: $BACKUP_DIR ($COPIED file(s))"

# ---- optional pruning (oldest first) -------------------------------------------
if [ "$KEEP" -gt 0 ]; then
    COUNT=0
    while IFS= read -r d; do
        COUNT=$((COUNT + 1))
        if [ "$COUNT" -gt "$KEEP" ]; then
            rm -rf "$d"
            echo "[backup] pruned: $(basename "$d")"
        fi
    done < <(find "$BACKUP_ROOT" -maxdepth 1 -type d -name 'dsh-safe-start-*' | sort -r)
fi

exit 0
