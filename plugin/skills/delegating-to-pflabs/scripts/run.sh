#!/usr/bin/env bash
# Run one PFLabs task, and come back only when it ends or needs you.
#   run.sh <work-dir> <run-dir> <brief-file> [thread-id] [-- extra pflabs flags]
#   run.sh --wait <run-dir>      wait again on a run already started
# Call it in the background. It ends in one of two ways:
#   ==== PFLABS NEEDS YOU ====   a question, a repeated failure, or a stall; PFLabs is still
#                                running. Answer or steer (<run-dir>/inbox), then --wait again.
#   ==== PFLABS RUN ENDED ====   the summary, and <run-dir>/pflabs.diff with what PFLabs changed.
# PFLabs runs outside this script's process tree: if this script is stopped (a host's
# limit on background commands), PFLabs goes on, and --wait picks it up again.
set -u
SELF="$0"
#: Alerts worth waking you for. Failed or refused commands are in the summary; PFLabs is told
#: why itself, and when it keeps failing, repeat_failure or errors_in_a_row comes.
NEEDS_YOU='^PFLABS-ALERT (question|repeat_failure|errors_in_a_row|stalled) '

snapshot() {  # snapshot <work-dir> <file>: the work dir's files as a git tree id, in <file>
    # A copy of the repo's index, so the user's own index is never touched.
    ( cd "$1" 2>/dev/null && git rev-parse --is-inside-work-tree >/dev/null 2>&1 || exit 0
      IDX="$(mktemp)" || exit 0
      cp "$(git rev-parse --git-path index)" "$IDX" 2>/dev/null || rm -f "$IDX"
      GIT_INDEX_FILE="$IDX" git add -A . >/dev/null 2>&1 \
          && GIT_INDEX_FILE="$IDX" git write-tree > "$2.tmp" 2>/dev/null && mv "$2.tmp" "$2"
      rm -f "$IDX" "$2.tmp" )
}

if [ "${1:-}" = "--snapshot" ]; then snapshot "$2" "$3"; exit 0; fi

summary() {  # summary <run-dir> <exit code>
    local RUN="$1" CODE="$2"
    echo "==== PFLABS RUN ENDED (exit $CODE) ===="
    if [ ! -s "$RUN/result.json" ]; then
        echo "No result.json: PFLabs ended before its run started. Last lines of $RUN/stderr.log:"
        tail -n 15 "$RUN/stderr.log"
        return
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        echo "Read $RUN/result.json and $RUN/reply.txt"
    else
        python3 - "$RUN/result.json" <<'PY'
import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
c = r.get("counts") or {}
paths = r.get("paths") or {}
print(f"status: {r.get('status')} | thread: {r.get('thread_id')} | {r.get('duration_s')}s | "
      f"{c.get('tool_calls', 0)} tool calls, {c.get('errors', 0)} errors, "
      f"{c.get('steers_read', 0)} steers read")
if r.get("error"):
    print(f"error: {r['error']}")
cmds = r.get("commands") or []
bad = [x for x in cmds if x.get("not_run") or x.get("exit_code") not in (None, 0)]
print(f"commands: {len(cmds)} run, {len(bad)} failed or not run"
      + (" (all of them: \"commands\" in result.json)" if cmds else ""))
for x in bad:
    print(f"  {x.get('command')} -> " + (f"NOT RUN: {x['not_run']}" if x.get("not_run")
                                         else f"exit {x.get('exit_code')}"))
reply = r.get("reply") or ""
if len(reply) <= 4000:
    print("reply:")
    print(reply if reply else "(none)")
else:
    print(f"reply: {len(reply)} characters, whole in {paths.get('result')} (\"reply\") and reply.txt")
PY
    fi
    if [ -s "$RUN/.base_tree" ] && [ -s "$RUN/.pflabs_tree" ]; then
        local W; W="$(cat "$RUN/work_dir")"
        git -C "$W" diff --binary "$(cat "$RUN/.base_tree")" "$(cat "$RUN/.pflabs_tree")" > "$RUN/pflabs.diff"
        if [ -s "$RUN/pflabs.diff" ]; then
            echo "PFLabs' changes ($RUN/pflabs.diff):"
            git -C "$W" diff --stat "$(cat "$RUN/.base_tree")" "$(cat "$RUN/.pflabs_tree")"
        else
            echo "PFLabs changed no files."
        fi
    else
        echo "Not a git work dir: no diff saved; see files_changed in $RUN/result.json"
    fi
}

needs_you() {  # needs_you <run-dir> <new alert lines>
    local RUN="$1" LINES="$2"
    echo "==== PFLABS NEEDS YOU (it is still running) ===="
    printf '%s\n' "$LINES"
    if command -v python3 >/dev/null 2>&1 && [ -s "$RUN/events.jsonl" ]; then
        local ASKED=0
        case "$LINES" in *"PFLABS-ALERT question "*) ASKED=1 ;; esac
        python3 - "$RUN/events.jsonl" "$ASKED" <<'PY'
import json, sys
events = []
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    try:
        events.append(json.loads(line))
    except ValueError:
        pass
asked = [e for e in events if e.get("kind") == "question"]
if asked and sys.argv[2] == "1":
    q = asked[-1]
    print(f"question: {q.get('question')}")
    if q.get("options"):
        print("options: " + " | ".join(map(str, q["options"])))
steps = [e for e in events if e.get("kind") in ("tool_call", "tool_result", "text")][-10:]
if steps:
    print("last steps:")
for e in steps:
    if e["kind"] == "tool_call":
        print(f"  call  {e.get('shown') or e.get('name')}")
    elif e["kind"] == "tool_result":
        err = e.get("reply", {}).get("error") if isinstance(e.get("reply"), dict) else None
        tail = f" exit {e['exit_code']}" if e.get("exit_code") is not None else ""
        print(f"  {e.get('status')}{tail}" + (f": {' '.join(str(err).split())[:300]}" if err else ""))
    else:
        print(f"  said  {' '.join(str(e.get('text', '')).split())[:300]}")
PY
    fi
    echo "Answer: echo \"/answer <text>\" >> $RUN/inbox | steer: echo \"<instruction>\" >> $RUN/inbox | stop: echo /stop >> $RUN/inbox"
    echo "Then wait again, in the background: $SELF --wait $RUN"
}

watch() {  # watch <run-dir>: until the run ends (summary) or needs you; exits
    local RUN="$1" PID="" i N SEEN NEW CODE
    for i in $(seq 1 100); do
        PID="$(cat "$RUN/pid" 2>/dev/null)"; [ -n "$PID" ] && break; sleep 0.1
    done
    if [ -z "$PID" ]; then echo "FAIL no PFLabs process was started in $RUN"; exit 2; fi
    trap 'echo "run.sh was stopped, but PFLabs is still running. To wait for it again, run in the background: $SELF --wait $RUN"; exit 143' TERM HUP INT
    while kill -0 "$PID" 2>/dev/null; do
        N="$(grep -cE "$NEEDS_YOU" "$RUN/stderr.log" 2>/dev/null)"; N="${N:-0}"
        SEEN="$(cat "$RUN/.alerts_reported" 2>/dev/null)"; SEEN="${SEEN:-0}"
        if [ "$N" -gt "$SEEN" ]; then
            NEW="$(grep -E "$NEEDS_YOU" "$RUN/stderr.log" | sed -n "$((SEEN + 1)),${N}p")"
            echo "$N" > "$RUN/.alerts_reported"
            needs_you "$RUN" "$NEW"
            exit 3
        fi
        sleep 2
    done
    trap - TERM HUP INT
    for i in $(seq 1 50); do [ -s "$RUN/exit_code" ] && break; sleep 0.2; done
    CODE="$(cat "$RUN/exit_code" 2>/dev/null)"; CODE="${CODE:-1}"
    summary "$RUN" "$CODE"
    exit "$CODE"
}

if [ "${1:-}" = "--wait" ]; then
    [ -n "${2:-}" ] && [ -d "$2" ] || { echo "usage: run.sh --wait <run-dir>" >&2; exit 2; }
    watch "$(cd "$2" && pwd)"
fi

if [ $# -lt 3 ]; then
    echo "usage: run.sh <work-dir> <run-dir> <brief-file> [thread-id] [-- extra pflabs flags]" >&2
    echo "       run.sh --wait <run-dir>" >&2
    exit 2
fi
WORK="$1"; RUN="$2"; BRIEF="$3"; shift 3
THREAD=""
if [ $# -gt 0 ] && [ "$1" != "--" ]; then THREAD="$1"; shift; fi
[ "${1:-}" = "--" ] && shift

PF="$(command -v pflabs 2>/dev/null)"
[ -z "$PF" ] && [ -x "$HOME/.local/bin/pflabs" ] && PF="$HOME/.local/bin/pflabs"
[ -z "$PF" ] && { echo "FAIL pflabs is not installed (run preflight.sh)"; exit 2; }
[ -d "$WORK" ] || { echo "FAIL work dir not found: $WORK"; exit 2; }
[ -s "$BRIEF" ] || { echo "FAIL brief file is missing or empty: $BRIEF"; exit 2; }
WORK="$(cd "$WORK" && pwd)"
mkdir -p "$RUN" && RUN="$(cd "$RUN" && pwd)"
case "$SELF" in /*) ;; *) SELF="$(cd "$(dirname "$SELF")" && pwd)/$(basename "$SELF")" ;; esac

EXTRA=("$@")
HAS_S=0; HAS_T=0
for a in "${EXTRA[@]+"${EXTRA[@]}"}"; do
    case "$a" in -S|--shell-allow-list) HAS_S=1 ;; --timeout) HAS_T=1 ;; esac
done
[ $HAS_S = 0 ] && EXTRA+=(-S recommended)
[ $HAS_T = 0 ] && EXTRA+=(--timeout 3600)

ARGS=()
[ -n "$THREAD" ] && ARGS+=(-r "$THREAD")
ARGS+=(-n "$(cat "$BRIEF")" --run-dir "$RUN")

: > "$RUN/stderr.log"
rm -f "$RUN/pid" "$RUN/exit_code" "$RUN/.alerts_reported" "$RUN/.base_tree" "$RUN/.pflabs_tree" "$RUN/pflabs.diff"
echo "$WORK" > "$RUN/work_dir"
snapshot "$WORK" "$RUN/.base_tree"
echo "PFLabs started in $WORK; run files in $RUN"
# Its own session, and not this script's child: a host that stops this script (and the
# process group or tree under it) leaves PFLabs running to the end of its --timeout.
# What PFLabs changed is taken as it ends, before anyone else edits the work dir.
INNER='self=$1; run=$2; work=$3; shift 3; echo $$ > "$run/pid"
cd "$work" || { echo 2 > "$run/exit_code"; exit 2; }
"$@" > "$run/reply.txt" 2> "$run/stderr.log" < /dev/null; code=$?
bash "$self" --snapshot "$work" "$run/.pflabs_tree"; echo $code > "$run/exit_code"'
LAUNCH=(bash -c "$INNER" pflabs-run "$SELF" "$RUN" "$WORK" "$PF" "${ARGS[@]}" "${EXTRA[@]}")
if command -v setsid >/dev/null 2>&1; then
    ( setsid "${LAUNCH[@]}" < /dev/null > /dev/null 2>&1 & )
elif command -v python3 >/dev/null 2>&1; then
    ( python3 -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
        "${LAUNCH[@]}" < /dev/null > /dev/null 2>&1 & )
else
    ( nohup "${LAUNCH[@]}" < /dev/null > /dev/null 2>&1 & )
fi
watch "$RUN"
