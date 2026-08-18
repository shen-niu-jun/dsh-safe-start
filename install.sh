#!/usr/bin/env bash
# dsh-safe-start installer: probe $DSH_HOME, install skills, idempotently merge
# AGENTS.md, copy scripts/templates, optionally register the watchdog in cron.
#
# Usage: ./install.sh [-h DSH_HOME] [-p profile] [-f] [--cron] [--no-agents]
#   -h <dir>       DSH home (default: $DSH_HOME env, then $HOME/.dsh)
#   -p <profile>   profile name used in placeholder replacement (default web)
#   -f             force-overwrite existing differing scripts/templates
#   --cron         register watchdog via crontab @reboot (uses env below)
#   --no-agents    skip the AGENTS.md merge
#   -s <dir>       source root (default: script's parent)
#
# Watchdog env (only with --cron):
#   WATCHDOG_PORT, WATCHDOG_INTERVAL, WATCHDOG_START_CMD
#   WATCHDOG_START_CMD must NOT contain single quotes, double quotes, backslash
#   or dollar signs: it is written verbatim into a generated wrapper via printf
#   %s, so unescaped " \ $ would corrupt the wrapper. Keep it a simple command
#   or a plain path (e.g. /path/to/start.sh).
#
# Zero third-party dependencies (bash + POSIX coreutils + awk).
set -euo pipefail

usage() {
    echo "usage: $0 [-h DSH_HOME] [-p profile] [-s source] [-f] [--cron] [--no-agents]" >&2
    exit "${1:-1}"
}

DSH_HOME="${DSH_HOME:-}"
PROFILE="web"
SOURCE_DIR=""
FORCE=0
CRON=0
NO_AGENTS=0

while [ $# -gt 0 ]; do
    case "$1" in
        -h) DSH_HOME="$2"; shift 2 ;;
        -p) PROFILE="$2"; shift 2 ;;
        -s) SOURCE_DIR="$2"; shift 2 ;;
        -f) FORCE=1; shift ;;
        --cron) CRON=1; shift ;;
        --no-agents) NO_AGENTS=1; shift ;;
        *) usage ;;
    esac
done

BEGIN_MARK='<!-- dsh-safe-start:begin -->'
END_MARK='<!-- dsh-safe-start:end -->'
TS=$(date +%Y%m%d-%H%M%S)

echo_step() { echo "[install] $*"; }
echo_warn() { echo "[install] WARNING: $*" >&2; }
echo_err()  { echo "[install] ERROR: $*" >&2; }

# ---- 1. probe DSH home --------------------------------------------------------
if [ -z "$DSH_HOME" ]; then
    for c in "$HOME/.dsh" "$HOME/.config/dsh"; do
        [ -d "$c/profiles" ] && { DSH_HOME="$c"; break; }
    done
fi
[ -n "$DSH_HOME" ] || { echo_err "could not detect DSH home; pass -h (e.g. -h \$HOME/.dsh)"; exit 1; }
[ -d "$DSH_HOME/profiles" ] || { echo_err "not a DSH home (no profiles dir): $DSH_HOME"; exit 1; }
echo_step "DSH home: $DSH_HOME"

# ---- 2. source layout -----------------------------------------------------------
[ -n "$SOURCE_DIR" ] || SOURCE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
for sub in skills scripts templates; do
    [ -d "$SOURCE_DIR/$sub" ] || { echo_err "source layout incomplete: missing $SOURCE_DIR/$sub"; exit 1; }
done
echo_step "source: $SOURCE_DIR"

# ---- 3. install skills -------------------------------------------------------------
for dir in "$SOURCE_DIR"/skills/*/; do
    [ -d "$dir" ] || continue
    NAME=$(basename "$dir")
    SRC="$dir/SKILL.md"
    [ -f "$SRC" ] || continue
    DEST_DIR="$DSH_HOME/skills/$NAME"
    mkdir -p "$DEST_DIR"
    DEST="$DEST_DIR/SKILL.md"
    if [ -f "$DEST" ] && cmp -s "$SRC" "$DEST"; then
        echo_step "skill up to date: $NAME"
        continue
    fi
    if [ -f "$DEST" ]; then
        cp "$DEST" "$DEST.bak-$TS"
        echo_step "backed up existing skill: $NAME/SKILL.md.bak-$TS"
    fi
    cp -f "$SRC" "$DEST"
    echo_step "installed skill: $NAME"
done

# ---- 4. idempotent AGENTS.md merge ----------------------------------------------------
if [ "$NO_AGENTS" != "1" ]; then
    TARGET="${AGENT_TARGET:-$DSH_HOME/AGENTS.md}"
    TPL="$SOURCE_DIR/templates/AGENTS.md"
    TMP="$(mktemp)"
    # escape & | \ in the DSH_HOME value for sed replacement
    ESC=$(printf '%s' "$DSH_HOME" | sed 's/[&|\\]/\\&/g')
    sed -e "s|{{DSH_HOME}}|$ESC|g" -e "s|{{PROFILE}}|$PROFILE|g" -e "s|{{WEB_PORT}}|${WEB_PORT:-3080}|g" "$TPL" > "$TMP.content"
    # block file holds ONLY the rendered content; markers are added by the merge below
    cp "$TMP.content" "$TMP.block"
    rm -f "$TMP.content"

    if [ ! -f "$TARGET" ]; then
        {
            printf '%s\n' "$BEGIN_MARK"
            cat "$TMP.block"
            printf '%s\n' "$END_MARK"
        } > "$TARGET"
        echo_step "AGENTS.md created: $TARGET"
    elif grep -qF "$BEGIN_MARK" "$TARGET"; then
        cp "$TARGET" "$TARGET.bak-$TS"
        echo_step "backed up: $TARGET.bak-$TS"
        # replace the old managed block (repairs a missing end marker too)
        awk -v begin="$BEGIN_MARK" -v endmark="$END_MARK" -v blockfile="$TMP.block" '
            index($0, begin) {
                print
                while ((getline line < blockfile) > 0) print line
                print endmark
                inblock = 1
                next
            }
            index($0, endmark) { inblock = 0; justEnded = 1; next }
            justEnded && /^[ \t]*$/ { next }
            justEnded { justEnded = 0 }
            !inblock { print }
        ' "$TARGET" > "$TARGET.tmp" && mv "$TARGET.tmp" "$TARGET"
        echo_step "AGENTS.md managed block replaced: $TARGET"
    else
        cp "$TARGET" "$TARGET.bak-$TS"
        echo_step "backed up: $TARGET.bak-$TS"
        {
            printf '\n\n%s\n' "$BEGIN_MARK"
            cat "$TMP.block"
            printf '%s\n' "$END_MARK"
        } >> "$TARGET"
        echo_step "AGENTS.md managed block appended: $TARGET"
    fi
    rm -f "$TMP" "$TMP.block"
fi

# ---- 5. copy scripts + templates --------------------------------------------------------
TOOL_DIR="$DSH_HOME/scripts/dsh-safe-start"
mkdir -p "$TOOL_DIR/templates"
copy_tree() { # $1 = source subdir, $2 = dest dir
    local sub="$1" dest="$2"
    for f in "$SOURCE_DIR/$sub"/*; do
        [ -f "$f" ] || continue
        local name dest_f
        name=$(basename "$f")
        dest_f="$dest/$name"
        if [ -f "$dest_f" ] && [ "$FORCE" != "1" ]; then
            if cmp -s "$f" "$dest_f"; then
                continue # identical, skip
            fi
            echo_warn "skip existing differing file (use -f to overwrite): $dest_f"
            continue
        fi
        cp -f "$f" "$dest_f"
        echo_step "installed $sub/$name -> $dest_f"
    done
}
copy_tree scripts "$TOOL_DIR"
copy_tree templates "$TOOL_DIR/templates"
chmod +x "$TOOL_DIR"/*.sh 2>/dev/null || true

# ---- 6. optional cron watchdog -------------------------------------------------------------
if [ "$CRON" = "1" ]; then
    WRAPPER="$TOOL_DIR/watchdog-cron.sh"
    {
        printf '#!/usr/bin/env bash\n'
        printf 'export PORT="%s"\n' "${WATCHDOG_PORT:-3080}"
        printf 'export INTERVAL="%s"\n' "${WATCHDOG_INTERVAL:-10}"
        printf 'export START_CMD="%s"\n' "${WATCHDOG_START_CMD:-}"
        printf 'export LOG_FILE="%s/watchdog.log"\n' "$TOOL_DIR"
        printf 'exec "%s/watchdog.sh"\n' "$TOOL_DIR"
    } > "$WRAPPER"
    chmod +x "$WRAPPER"
    if command -v crontab >/dev/null 2>&1; then
        ( crontab -l 2>/dev/null | grep -v 'dsh-safe-start watchdog' ; \
          printf '@reboot %s # dsh-safe-start watchdog\n' "$WRAPPER" ) | crontab -
        echo_step "cron @reboot entry added: $WRAPPER"
    else
        echo_warn "crontab not found; watchdog wrapper written to $WRAPPER (register manually)"
    fi
else
    echo_step "watchdog cron registration skipped (pass --cron to enable)"
fi

# ---- 7. summary ----------------------------------------------------------------------------
echo
echo "== dsh-safe-start install summary =="
echo "  skills    : $DSH_HOME/skills/dsh-beginner-self-config, dsh-safe-config, dsh-crash-recovery, dsh-plugin-install, dsh-plugin-dev"
if [ "$NO_AGENTS" != "1" ]; then echo "  AGENTS.md : $TARGET (managed block)"; fi
echo "  toolkit   : $TOOL_DIR (backup/rollback/watchdog/healthcheck + templates)"
if [ "$CRON" = "1" ]; then echo "  watchdog  : crontab @reboot -> $WRAPPER"; fi
echo
echo "Next steps:"
echo "  1. New sessions will auto-load the installed skills."
echo "  2. Review $DSH_HOME/AGENTS.md once; it is now the service config iron rules."
echo "  3. Try it:  $TOOL_DIR/backup.sh   and   $TOOL_DIR/healthcheck.ps1"
exit 0
