#!/usr/bin/env bash
# Sets PFLabs up and checks it, so the user only has to approve a sign-in in the browser.
#   preflight.sh [--domain https://SERVER] [--force]   install, update, check; start a sign-in if needed
#   preflight.sh --wait-login                           wait (up to 10 min) for that sign-in
# One line per step. Exit 0 = ready, 2 = the user must act (the last line says what), 1 = failed.
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
SKILL="$(dirname "$(dirname "$SELF")")"
STATE="${XDG_CACHE_HOME:-$HOME/.cache}/pflabs-plugin"
STAMP="$STATE/preflight-ok"
mkdir -p "$STATE"
# Claude's shell leaves stdin open, and pflabs reads a piped stdin as the prompt: give it none.
exec </dev/null
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }   # macOS has no `timeout`
fresh() { [ -n "$(find "$1" -mmin -720 2>/dev/null)" ]; }   # touched in the last 12 hours

DOMAIN="" FORCE="" WAIT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --domain) DOMAIN="$2"; shift ;;
        --force) FORCE=1 ;;
        --wait-login) WAIT=1 ;;
        *) echo "FAIL usage: preflight.sh [--domain https://SERVER] [--force] | --wait-login"; exit 1 ;;
    esac
    shift
done
case "$DOMAIN" in ""|http://*|https://*) ;; *) DOMAIN="https://$DOMAIN" ;; esac

find_pflabs() {
    PF="$(command -v pflabs 2>/dev/null)"
    [ -z "$PF" ] && [ -x "$HOME/.local/bin/pflabs" ] && PF="$HOME/.local/bin/pflabs"
}
signed_in() { limit 45 "$PF" whoami 2>&1 | grep -q '^Models:'; }
# `pflabs login` prints "Open this link to sign in to SERVER:", a blank line, then the link indented.
login_url() { sed -n 's|^  *\(https\{0,1\}://[^ ]*\) *$|\1|p' "$STATE/login.log" 2>/dev/null | head -1; }
login_running() { [ -f "$STATE/login.pid" ] && kill -0 "$(cat "$STATE/login.pid")" 2>/dev/null; }

find_pflabs

# --- Waiting for a sign-in that an earlier call started -------------------------------------
if [ -n "$WAIT" ]; then
    [ -z "$PF" ] && { echo "FAIL pflabs is not installed. Run preflight.sh first."; exit 1; }
    for _ in $(seq 1 300); do
        if grep -q '^Signed in' "$STATE/login.log" 2>/dev/null || ! login_running; then break; fi
        sleep 2
    done
    if signed_in; then
        echo "OK   signed in"
        exec "$SELF" --force
    fi
    echo "FAIL sign-in did not finish: $(tail -3 "$STATE/login.log" 2>/dev/null | tr '\n' ' ')"
    echo "Run preflight.sh again for a new link."
    exit 1
fi

# --- Where the server is: the one PFLabs already uses, else --domain, else the plugin's own ---
SAVED=""
[ -n "$PF" ] && SAVED="$(limit 30 "$PF" whoami 2>/dev/null | sed -n 's/^Server: \(http.*\)$/\1/p')"
# A typed address is kept until PFLabs saves its own at sign-in (the installer does not save it).
[ -n "$DOMAIN" ] && echo "${DOMAIN%/}" >"$STATE/server"
SERVER="${SAVED:-${DOMAIN:-$(cat "$STATE/server" 2>/dev/null)}}"
SERVER="${SERVER:-$(cat "$SKILL/server" 2>/dev/null)}"
SERVER="${SERVER%/}"

# --- Update, on every call: a new CLI or plugin version is taken as soon as it is out --------
# (headless runs never update themselves). One quick request when there is nothing new.
update() {
    OUT="$(PFLABS_DOMAIN="${SAVED:-$SERVER}" limit 300 "$PF" update 2>&1)"
    case "$OUT" in
        *"is installed"*) echo "OK   updated: $(printf '%s' "$OUT" | tail -1)" ;;
        *"up to date"*) echo "OK   up to date: $(printf '%s' "$OUT" | tail -1)" ;;
        *) echo "OK   update skipped: $(printf '%s' "$OUT" | tail -1)" ;;
    esac
    # The plugin itself, when it came from a git marketplace (claude.ai-synced ones update alone).
    # It is in use from the next session, or after /reload-plugins.
    if command -v claude >/dev/null 2>&1; then
        ( limit 120 claude plugin marketplace update pflabs && limit 120 claude plugin update pflabs@pflabs ) \
            >"$STATE/plugin-update.log" 2>&1 </dev/null &
    fi
}
[ -n "$PF" ] && update

# --- Signed in and checked within 12 hours, and pflabs not changed since: skip the round trips
if [ -z "$FORCE" ] && [ -n "$PF" ] && fresh "$STAMP" \
        && [ -z "$(find "$(readlink -f "$PF" 2>/dev/null || echo "$PF")" -newer "$STAMP" 2>/dev/null)" ]; then
    echo "OK   pflabs ready (sign-in checked in the last 12 hours)"
    exit 0
fi

# --- Install ----------------------------------------------------------------------------------
if [ -z "$PF" ]; then
    if [ -z "$SERVER" ]; then
        echo "NEED_SERVER the PFLabs CLI is not installed and no PFLabs server is known."
        echo "Ask the user for their PFLabs address (e.g. app.example.com), then run: preflight.sh --domain <address>"
        exit 2
    fi
    echo "...  installing the PFLabs CLI from $SERVER"
    if ! limit 600 bash -c 'curl -fsSL "$1/cli/install.sh" | PFLABS_DOMAIN="$1" bash' _ "$SERVER" \
            </dev/null >"$STATE/install.log" 2>&1; then
        echo "FAIL install: $(tail -5 "$STATE/install.log" | tr '\n' ' ')"
        exit 1
    fi
    find_pflabs
    [ -z "$PF" ] && { echo "FAIL install: finished, but no pflabs was found. Log: $STATE/install.log"; exit 1; }
    echo "OK   installed: $(limit 30 "$PF" --version 2>&1 | head -1)"
fi
command -v pflabs >/dev/null 2>&1 || echo "OK   pflabs: found at $PF (not on PATH; run.sh uses this path)"

# --- Sign in: start it, open the browser, and hand the link to Claude ------------------------
if ! signed_in; then
    LOGIN_SERVER="${SAVED:-$SERVER}"
    if [ -z "$LOGIN_SERVER" ]; then
        echo "NEED_SERVER no PFLabs server is known. Ask the user for their PFLabs address, then run: preflight.sh --domain <address>"
        exit 2
    fi
    if ! login_running; then
        : >"$STATE/login.log"
        PYTHONUNBUFFERED=1 nohup "$PF" login --no-browser --domain "$LOGIN_SERVER" </dev/null >"$STATE/login.log" 2>&1 &
        echo $! >"$STATE/login.pid"
        URL=""
        for _ in $(seq 1 30); do
            URL="$(login_url)"
            [ -n "$URL" ] && break
            login_running || break
            sleep 0.5
        done
        if [ -z "$URL" ]; then
            echo "FAIL sign-in could not start: $(tail -3 "$STATE/login.log" | tr '\n' ' ')"
            exit 1
        fi
        if [ "$(uname -s)" = Darwin ]; then open "$URL" >/dev/null 2>&1
        elif [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then xdg-open "$URL" >/dev/null 2>&1 &
        fi
    fi
    URL="$(login_url)"
    echo "LOGIN sign in to $LOGIN_SERVER at: $URL"
    echo "Give the user this link (it may already be open in their browser), then run in the background: $SELF --wait-login"
    exit 2
fi
echo "OK   signed in: $(limit 45 "$PF" whoami 2>&1 | grep -E '^(Server|Models):' | tr '\n' ' ')"

HELP="$(limit 45 "$PF" --help 2>&1)"
if printf '%s' "$HELP" | grep -q -- '--run-dir' && printf '%s' "$HELP" | grep -q 'pflabs report'; then
    echo "OK   version: $(limit 30 "$PF" --version 2>&1 | head -1) has --run-dir and report"
else
    echo "FAIL version: $(limit 30 "$PF" --version 2>&1 | head -1) has no --run-dir / report, and the server offers nothing newer. The PFLabs team has to release a newer CLI on this server."
    exit 1
fi
command -v python3 >/dev/null 2>&1 \
    && echo "OK   python3: run summaries will be printed" \
    || echo "OK   python3: not found; read <run-dir>/result.json yourself after each run"
touch "$STAMP"
exit 0
