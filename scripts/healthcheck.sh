#!/usr/bin/env bash
# dsh-safe-start healthcheck (bash): one-shot DSH health check across the four
# verification layers (config / boot manifest / plugin bundles / manual).
#   L1 config : validate $DSH_HOME/profiles/$PROFILE/package.json (node JSON.parse,
#               or a basic brace check when node is absent).
#   L2 boot   : fetch $BASE_URL/, look for window.__DSH_BOOT__, count plugin urls.
#   L3 load   : request every plugin client.js url from the boot manifest; non-200
#               means that plugin failed to load (the classic "插件加载失败" symptom).
#   L4 func   : not automatable; prints a manual reminder.
# Exit code: 0 = all automatic layers pass; 1 = service up but some check failed;
#            2 = service unreachable; 3 = config layer could not run.
#
# Usage: all settings via environment variables:
#   DSH_HOME        DSH home (required for L1)
#   PROFILE         profile name                (default web)
#   BASE_URL        web root to probe           (default http://127.0.0.1:3080)
#   PORT            TCP port for liveness       (default 3080)
#   EXPECTED_PLUGIN optional plugin id that must appear in the boot manifest
#   SKIP_CONFIG     1 = skip L1                 (default 0)
#   QUIET           1 = only summary lines      (default 0)
# Example: DSH_HOME="$HOME/.dsh" ./healthcheck.sh
# Requires: curl for HTTP checks (L2/L3). L1 needs node, falls back to a basic
# brace check when node is missing. Zero other dependencies.
set -euo pipefail

DSH_HOME="${DSH_HOME:-}"
PROFILE="${PROFILE:-web}"
BASE_URL="${BASE_URL:-http://127.0.0.1:3080}"
PORT="${PORT:-3080}"
EXPECTED_PLUGIN="${EXPECTED_PLUGIN:-}"
SKIP_CONFIG="${SKIP_CONFIG:-0}"
QUIET="${QUIET:-0}"

EXIT=0
pass() { [ "$QUIET" = "1" ] || echo "PASS: $*"; }
warn() { echo "WARN: $*"; }
fail() { echo "FAIL: $*"; EXIT=1; }

# ---- L0: TCP liveness ---------------------------------------------------------
port_up() {
    if (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then
        return 0
    fi
    return 1
}
if ! port_up; then
    echo "FAIL: service unreachable on port $PORT (TCP)"
    exit 2
fi

# ---- L1: config layer ----------------------------------------------------------
if [ "$SKIP_CONFIG" != "1" ]; then
    pkg="$DSH_HOME/profiles/$PROFILE/package.json"
    if [ -z "$DSH_HOME" ] || [ ! -f "$pkg" ]; then
        echo "FAIL: config: package.json missing (DSH_HOME=$DSH_HOME, $pkg)"
        EXIT=3
    elif command -v node >/dev/null 2>&1; then
        if node -e "JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'))" "$pkg" >/dev/null 2>&1; then
            pass "config: package.json valid JSON"
        else
            fail "config: package.json INVALID JSON: $pkg"
        fi
    else
        # no node: basic sanity (starts with {, ends with }, no BOM)
        if [ "$(head -c1 "$pkg")" = "{" ] && [ "$(tail -c1 "$pkg")" = "}" ]; then
            pass "config: package.json basic check OK (node not available)"
        else
            fail "config: package.json looks INVALID (node not available): $pkg"
        fi
    fi
else
    pass "config: skipped by SKIP_CONFIG"
fi

# ---- L2 + L3: boot manifest and bundles -----------------------------------------
BODY=""
if command -v curl >/dev/null 2>&1; then
    BODY="$(curl -s --max-time 10 "$BASE_URL/" 2>/dev/null || true)"
else
    echo "WARN: curl not found; skipping L2/L3 (install curl or run the ps1 version)"
fi

if [ -n "$BODY" ]; then
    if ! echo "$BODY" | grep -q '__DSH_BOOT__'; then
        fail "boot: window.__DSH_BOOT__ not found on $BASE_URL/"
    else
        rev="$(echo "$BODY" | grep -oE '"rev":"[^"]*"' | head -1)"
        nurls="$(echo "$BODY" | grep -oE '"url":"[^"]*client\.js[^"]*"' | wc -l | tr -d ' ')"
        pass "boot: __DSH_BOOT__ found ($rev, $nurls plugin url(s))"
        if [ -n "$EXPECTED_PLUGIN" ] && ! echo "$BODY" | grep -q "$EXPECTED_PLUGIN"; then
            fail "boot: expected plugin missing from boot manifest: $EXPECTED_PLUGIN"
        fi
        # L3: probe each plugin client.js
        total=0; okc=0; bad=""
        while IFS= read -r u; do
            [ -z "$u" ] && continue
            total=$((total + 1))
            code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "$BASE_URL$u" 2>/dev/null || echo 000)"
            if [ "$code" = "200" ]; then
                okc=$((okc + 1))
            else
                bad="$bad ${u%%\?*}(HTTP $code)"
            fi
        done < <(echo "$BODY" | grep -oE '"url":"[^"]*client\.js[^"]*"' | sed 's/"url":"//; s/"$//')
        if [ "$total" -gt 0 ] && [ "$okc" -eq "$total" ]; then
            pass "load: $okc/$total plugin client.js all 200"
        elif [ "$total" -gt 0 ]; then
            fail "load: $okc/$total ok; failures:$bad"
        else
            warn "load: no plugin urls parsed from boot manifest"
        fi
    fi
elif command -v curl >/dev/null 2>&1; then
    fail "boot: no response from $BASE_URL/ (curl exit $?)"
fi

# ---- L4: functional (manual) -------------------------------------------------------
pass "manual: open the UI and confirm the target entry/tool is usable"

echo "result: exit=$EXIT"
exit "$EXIT"
