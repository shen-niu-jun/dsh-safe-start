#!/usr/bin/env bash
# dsh-safe-start watchdog (bash): poll the DSH web port and relaunch when down
# (debounced). Optional AUTO_ROLLBACK: if the service goes DOWN again within
# CRASH_WINDOW seconds after a relaunch, CRASH_THRESHOLD times in a row, run
# rollback.sh -L -y to restore the newest config snapshot, then relaunch.
#
# Usage: all settings via environment variables (safe defaults):
#   PORT             port to probe                 (default 3080)
#   HOST             host to probe                 (default 127.0.0.1)
#   INTERVAL         poll interval seconds         (default 10)
#   START_CMD        shell command to relaunch     (default empty = monitor only)
#   RESTART_COOLDOWN min seconds between restarts  (default 60)
#   MAX_RESTARTS     restart cap, 0 = unlimited    (default 0)
#   LOG_FILE         optional log file             (default empty)
#   ONCE             1 = single check then exit    (default 0)
#   QUIET            1 = do not log routine UP     (default 0)
#   AUTO_ROLLBACK    1 = enable auto rollback      (default 0)
#   DSH_HOME         DSH home for rollback.sh      (default $DSH_HOME env)
#   BACKUP_ROOT      optional backup root for rollback.sh
#   ROLLBACK_SCRIPT  path to rollback.sh           (default: rollback.sh next to this script)
#   CRASH_WINDOW     DOWN within N s of relaunch counts as crash (default 90)
#   CRASH_THRESHOLD  consecutive crashes before rollback (default 2)
#
# Example:
#   PORT=3080 START_CMD='cd /opt/dsh && pnpm dsh web > dsh-web.log 2>&1' ./watchdog.sh
#   PORT=3080 DSH_HOME="$HOME/.dsh" AUTO_ROLLBACK=1 START_CMD='...' ./watchdog.sh
# Zero third-party dependencies: uses bash /dev/tcp for the probe (relaunch via nohup).
set -euo pipefail

PORT="${PORT:-3080}"
HOST="${HOST:-127.0.0.1}"
INTERVAL="${INTERVAL:-10}"
START_CMD="${START_CMD:-}"
RESTART_COOLDOWN="${RESTART_COOLDOWN:-60}"
MAX_RESTARTS="${MAX_RESTARTS:-0}"
LOG_FILE="${LOG_FILE:-}"
ONCE="${ONCE:-0}"
QUIET="${QUIET:-0}"
AUTO_ROLLBACK="${AUTO_ROLLBACK:-0}"
DSH_HOME="${DSH_HOME:-}"
BACKUP_ROOT="${BACKUP_ROOT:-}"
ROLLBACK_SCRIPT="${ROLLBACK_SCRIPT:-}"
CRASH_WINDOW="${CRASH_WINDOW:-90}"
CRASH_THRESHOLD="${CRASH_THRESHOLD:-2}"

log() { # $1 = level, rest = message
    local line
    line="$(date '+%Y-%m-%d %H:%M:%S') [$1] ${*:2}"
    echo "$line"
    [ -n "$LOG_FILE" ] && echo "$line" >> "$LOG_FILE"
}

# port_up: bash built-in /dev/tcp probe; no curl/nc needed.
port_up() {
    if (exec 3<>"/dev/tcp/$HOST/$PORT") 2>/dev/null; then
        return 0
    fi
    return 1
}

# do_rollback: restore newest snapshot via rollback.sh -L -y. Returns 0 on success.
do_rollback() {
    [ "$AUTO_ROLLBACK" = "1" ] || return 1
    [ -n "$DSH_HOME" ] || { log ERROR "auto rollback needs DSH_HOME"; return 1; }
    local script="${ROLLBACK_SCRIPT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/rollback.sh}"
    [ -f "$script" ] || { log ERROR "rollback script not found: $script"; return 1; }
    local args=(-h "$DSH_HOME" -L -y)
    [ -n "$BACKUP_ROOT" ] && args+=(-b "$BACKUP_ROOT")
    log WARN "crash threshold reached; attempting auto rollback to newest snapshot"
    if "$script" "${args[@]}" >> "${LOG_FILE:-/dev/null}" 2>&1; then
        log INFO "auto rollback OK (snapshot restored)"
        return 0
    fi
    log ERROR "auto rollback failed; service remains DOWN"
    return 1
}

RB_MODE="off"
[ "$AUTO_ROLLBACK" = "1" ] && RB_MODE="on(threshold=$CRASH_THRESHOLD, window=${CRASH_WINDOW}s)"
log INFO "watchdog started (port $HOST:$PORT, interval ${INTERVAL}s, cooldown ${RESTART_COOLDOWN}s, maxRestarts=$MAX_RESTARTS, autoRollback=$RB_MODE)"
RESTART_COUNT=0
LAST_RESTART=0
CRASH_STREAK=0

while true; do
    if port_up; then
        [ "$QUIET" = "1" ] || log INFO "service UP"
    else
        log WARN "service DOWN"
        NOW=$(date +%s)
        ELAPSED=$((NOW - LAST_RESTART))

        # crash streak: DOWN again shortly after a relaunch
        if [ "$LAST_RESTART" -gt 0 ] && [ "$ELAPSED" -lt "$CRASH_WINDOW" ]; then
            CRASH_STREAK=$((CRASH_STREAK + 1))
        else
            CRASH_STREAK=1
        fi
        log INFO "crash streak: $CRASH_STREAK/$CRASH_THRESHOLD (window ${CRASH_WINDOW}s)"

        if [ "$AUTO_ROLLBACK" = "1" ] && [ "$CRASH_STREAK" -ge "$CRASH_THRESHOLD" ]; then
            if do_rollback; then
                CRASH_STREAK=0
                if [ -n "$START_CMD" ]; then
                    nohup sh -c "$START_CMD" >> "${LOG_FILE:-/dev/null}" 2>&1 &
                    RESTART_COUNT=$((RESTART_COUNT + 1))
                    LAST_RESTART=$NOW
                    log INFO "restarted after auto rollback (attempt #$RESTART_COUNT)"
                else
                    log WARN "no START_CMD configured; skipped relaunch after rollback"
                fi
            fi
        else
            CAP_OK=1
            if [ "$MAX_RESTARTS" -gt 0 ] && [ "$RESTART_COUNT" -ge "$MAX_RESTARTS" ]; then
                CAP_OK=0
            fi
            if [ "$ELAPSED" -ge "$RESTART_COOLDOWN" ] && [ "$CAP_OK" = "1" ]; then
                if [ -n "$START_CMD" ]; then
                    # relaunch detached; keep its output in the log
                    nohup sh -c "$START_CMD" >> "${LOG_FILE:-/dev/null}" 2>&1 &
                    RESTART_COUNT=$((RESTART_COUNT + 1))
                    LAST_RESTART=$NOW
                    log INFO "restart triggered (attempt #$RESTART_COUNT)"
                else
                    log WARN "service DOWN but no START_CMD configured; not restarting"
                fi
            else
                log WARN "restart suppressed (cooldown ${ELAPSED}s/${RESTART_COOLDOWN}s, capOk=$CAP_OK, count=$RESTART_COUNT)"
            fi
        fi
    fi

    if [ "$ONCE" = "1" ]; then
        if port_up; then log INFO "once-check: UP"; exit 0; fi
        log INFO "once-check: DOWN"; exit 1
    fi
    sleep "$INTERVAL"
done
