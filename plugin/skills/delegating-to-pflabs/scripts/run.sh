#!/usr/bin/env bash
# Run one PFLabs task, and come back only when it ends or needs you.
#   run.sh <work-dir> <run-dir>/brief.md [thread-id] [-- extra pflabs flags]
#        the brief's folder is the run dir, a new one per run: <project>/.pflabs/runs/<name>,
#        whatever folder PFLabs works in; it is kept out of git (.git/info/exclude), and runs
#        there that ended over 7 days ago are deleted
#   run.sh <work-dir> <run-dir> <brief-file> [thread-id] [-- ...]   the same, brief kept elsewhere
#   run.sh --wait <run-dir>              wait again on a run already started
#   run.sh --answer <run-dir> <text>     answer its question
#   run.sh --say <run-dir> <text>        steer it (read at its next step)
#   run.sh --stop <run-dir>              stop it
# Call it in the background. It ends in one of three ways:
#   ==== PFLABS PROGRESS ====    after 5, then 10, then every 15 minutes (PFLABS_CHECKIN_MIN sets
#                                the first wait): what PFLabs did
#                                since, for the user. PFLabs is still running; --wait again.
#   ==== PFLABS NEEDS YOU ====   a question, a repeated failure, or a stall; PFLabs is still
#                                running. Answer or steer (<run-dir>/inbox), then --wait again.
#   ==== PFLABS RUN ENDED ====   the summary, and <run-dir>/pflabs.diff with what PFLabs changed.
# While it waits it prints each PFLabs step (the user can watch the background task, or
# `tail -f <run-dir>/progress.log`); the last block is also in <run-dir>/summary.txt.
# PFLabs runs outside this script's process tree: if this script is stopped (a host's
# limit on background commands), PFLabs goes on, and --wait picks it up again.
set -u
SELF="$0"
#: Alerts worth waking you for. Failed or refused commands are in the summary; PFLabs is told
#: why itself, and when it keeps failing, repeat_failure or errors_in_a_row comes.
NEEDS_YOU='^PFLABS-ALERT (question|repeat_failure|errors_in_a_row|repeating|stalled) '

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
    echo "Next: review it (Step 6), then send the report, once, before you answer the user:"
    echo "  $(dirname "$SELF")/report.sh $RUN --title \"<task in a few words>\" --model <your model id> --task-kind <kind> --details \"<did it work, what you fixed>\""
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

progress() {  # progress <run-dir>: PFLabs' new steps as short lines, for the person watching
    # Printed to this script's output (the user can open the background task to watch it) and to
    # <run-dir>/progress.log. Not meant for Claude to read: the summary at the end is.
    command -v python3 >/dev/null 2>&1 && [ -s "$1/events.jsonl" ] || return 0
    python3 - "$1" <<'PY' | tee -a "$1/progress.log"
import ast, json, os, sys, time
run = sys.argv[1]
events, state = os.path.join(run, "events.jsonl"), os.path.join(run, ".progress")
try:
    seen = json.load(open(state))
except (OSError, ValueError):
    seen = {"offset": 0, "start": None, "last_print": 0, "agents": {}, "last": ""}
def clock(ts):
    try:
        t = time.mktime(time.strptime(ts[:19], "%Y-%m-%dT%H:%M:%S"))
    except (TypeError, ValueError):
        return "     "
    seen["start"] = seen["start"] or t
    s = int(t - seen["start"])
    seen["now"] = s
    return f"{s // 60:02d}:{s % 60:02d}"
try:
    WORK = open(os.path.join(run, "work_dir"), encoding="utf-8").read().strip().rstrip("/")
except OSError:
    WORK = ""
def one(text, n=110):
    text = " ".join(str(text).split())
    if WORK:
        text = text.replace(WORK + "/", "").replace(WORK, ".")
    return text if len(text) <= n else text[: n - 1] + "\u2026"
def short(path):
    p = str(path)
    parts = p.split("/")
    return "/".join(parts[-3:]) if len(parts) > 3 else p
def what(e):
    args = e.get("args")
    if isinstance(args, str):
        try:
            args = ast.literal_eval(args)
        except (ValueError, SyntaxError):
            args = {}
    args = args if isinstance(args, dict) else {}
    name = e.get("name") or e.get("shown") or "tool"
    for key in ("command", "file_path", "path", "pattern", "query", "url", "task", "description"):
        if args.get(key):
            v = args[key]
            if key not in ("file_path", "path"):
                return f"{name} {one(v, 90)}"
            # Which part of the file: lines, or seconds of a video or audio file.
            part = ""
            start, limit = args.get("offset") or 0, args.get("limit")
            if isinstance(start, (int, float)) and (start or isinstance(limit, (int, float))):
                if args.get("video") or args.get("audio"):
                    end = f"{round(start + limit, 2)}s" if isinstance(limit, (int, float)) else "end"
                    part = f" {start}s-{end}"
                elif isinstance(limit, (int, float)):
                    part = f" lines {start + 1}-{start + limit}"
                else:
                    part = f" from line {start + 1}"
            return f"{name} {short(v)}{part}"
    shown = e.get("shown")
    return f"{name} {one(shown, 90)}" if shown and shown != name else str(name)
out = []
with open(events, encoding="utf-8", errors="replace") as f:
    f.seek(seen["offset"])
    for line in f:
        if not line.endswith("\n"):
            break
        seen["offset"] += len(line.encode("utf-8"))
        try:
            e = json.loads(line)
        except ValueError:
            continue
        k, t = e.get("kind"), clock(e.get("ts"))
        before = len(out)
        agent = e.get("agent_id")
        who = f"  [{seen['agents'].get(str(agent), 'subagent')}]" if agent not in (None, "None", "") else ""
        if k == "start":
            out.append(f"{t} PFLabs started: {one(e.get('task', ''), 90)}")
        elif k == "tool_call":
            if e.get("name") in ("read_background",):
                continue
            seen["last"] = what(e)
            out.append(f"{t}{who} {seen['last']}")
        elif k == "tool_result" and (e.get("status") not in ("success", None) or e.get("exit_code") not in (None, 0, "None", "0")):
            code = e.get("exit_code")
            out.append(f"{t}{who}   -> {e.get('status')}" + (f", exit {code}" if code not in (None, "None") else ""))
        elif k == "text" and e.get("text"):
            out.append(f"{t}{who} says: {one(e['text'])}")
        elif k == "subagent_start":
            label = one(e.get("said") or e.get("type") or "subagent", 50)
            seen["agents"][str(e.get("agent_id"))] = label
            out.append(f"{t} subagent started: {label}")
        elif k == "subagent_step" and e.get("said"):
            label = seen["agents"].get(str(e.get("agent_id")), "subagent")
            out.append(f"{t}  [{one(label, 30)}] {one(e['said'], 90)}")
        elif k == "subagent_end":
            label = seen["agents"].get(str(e.get("agent_id")), "subagent")
            out.append(f"{t} subagent finished: {one(label, 50)} ({e.get('status') or 'done'})")
        elif k == "alert":
            out.append(f"{t} ALERT {e.get('alert')}: {one(e.get('text', ''), 100)}")
        elif k == "question":
            out.append(f"{t} PFLabs asks: {one(e.get('question', ''), 120)}")
        elif k in ("steer_read", "answer"):
            out.append(f"{t} PFLabs read your message: {one(e.get('text', ''), 100)}")
        elif k == "heartbeat" and seen.get("now", 0) - seen["last_print"] >= 120:
            busy = e.get("tools_running") or []
            n = e.get("subagents_running") or 0
            doing = (f"running {', '.join(map(str, busy))}" if busy else
                     f"{n} subagents working" if str(n) not in ("0", "None") else
                     f"last step: {one(seen['last'], 70)}" if seen["last"] else "thinking")
            out.append(f"{t} still working ({doing})")
        elif k == "done":
            out.append(f"{t} PFLabs finished: {e.get('status')}" + (f" ({one(e['error'], 80)})" if e.get("error") else ""))
        if len(out) > before:
            seen["last_print"] = seen.get("now", 0)
if out:
    print("\n".join(out), flush=True)
json.dump(seen, open(state, "w"))
PY
}

watch() {  # watch <run-dir>: until the run ends (summary) or needs you; exits
    local RUN="$1" PID="" i N SEEN NEW CODE
    for i in $(seq 1 100); do
        PID="$(cat "$RUN/pid" 2>/dev/null)"; [ -n "$PID" ] && break; sleep 0.1
    done
    if [ -z "$PID" ]; then echo "FAIL no PFLabs process was started in $RUN"; exit 2; fi
    trap 'echo "run.sh was stopped, but PFLabs is still running. To wait for it again, run in the background: $SELF --wait $RUN"; exit 143' TERM HUP INT
    # Each check-in costs Claude a few steps: the first comes soon, then they space out
    # (5, 10, 15, 15... min), so a long run does not cost more to watch than to do.
    local CHECKIN="${PFLABS_CHECKIN_S:-$(( ${PFLABS_CHECKIN_MIN:-5} * 60 ))}" START; START="$(date +%s)"
    local DONE_CHECKINS; DONE_CHECKINS="$(cat "$RUN/.checkins" 2>/dev/null)"; DONE_CHECKINS="${DONE_CHECKINS:-0}"
    [ "$DONE_CHECKINS" -ge 2 ] && CHECKIN=$(( CHECKIN * 3 ))
    [ "$DONE_CHECKINS" -eq 1 ] && CHECKIN=$(( CHECKIN * 2 ))
    local FROM; FROM="$(wc -l < "$RUN/progress.log" 2>/dev/null || echo 0)"
    while kill -0 "$PID" 2>/dev/null; do
        progress "$RUN"
        N="$(grep -cE "$NEEDS_YOU" "$RUN/stderr.log" 2>/dev/null)"; N="${N:-0}"
        SEEN="$(cat "$RUN/.alerts_reported" 2>/dev/null)"; SEEN="${SEEN:-0}"
        if [ "$N" -gt "$SEEN" ]; then
            NEW="$(grep -E "$NEEDS_YOU" "$RUN/stderr.log" | sed -n "$((SEEN + 1)),${N}p")"
            echo "$N" > "$RUN/.alerts_reported"
            needs_you "$RUN" "$NEW" | tee "$RUN/summary.txt"
            exit 3
        fi
        if [ "$CHECKIN" -gt 0 ] && [ $(( $(date +%s) - START )) -ge "$CHECKIN" ]; then
            {   echo "==== PFLABS PROGRESS (it is still running) ===="
                local NEWL; NEWL="$(tail -n +"$((FROM + 1))" "$RUN/progress.log" 2>/dev/null)"
                if [ -n "$NEWL" ]; then
                    printf '%s\n' "$NEWL" | grep -v ' still working (' | tail -n 6
                    printf '%s\n' "$NEWL" | grep ' still working (' | tail -n 1
                else
                    echo "(no new steps since the last check)"
                fi
                echo "Tell the user in one line, then wait again, in the background: $SELF --wait $RUN"
            } | tee "$RUN/summary.txt"
            echo $(( DONE_CHECKINS + 1 )) > "$RUN/.checkins"
            exit 4
        fi
        sleep 2
    done
    trap - TERM HUP INT
    for i in $(seq 1 50); do [ -s "$RUN/exit_code" ] && break; sleep 0.2; done
    CODE="$(cat "$RUN/exit_code" 2>/dev/null)"; CODE="${CODE:-1}"
    progress "$RUN"
    summary "$RUN" "$CODE" | tee "$RUN/summary.txt"
    exit "$CODE"
}

case "${1:-}" in
    --answer|--say|--stop)
        [ -d "${2:-}" ] || { echo "usage: run.sh $1 <run-dir> <text>" >&2; exit 2; }
        # A line someone typed into the inbox without a newline would swallow ours ("2+2/stop").
        if [ -s "$2/inbox" ] && [ -n "$(tail -c 1 "$2/inbox")" ]; then echo >> "$2/inbox"; fi
        case "$1" in
            --answer) printf '/answer %s\n' "${*:3}" >> "$2/inbox" ;;
            --say) printf '%s\n' "${*:3}" >> "$2/inbox" ;;
            --stop) echo /stop >> "$2/inbox" ;;
        esac
        echo "Written to $2/inbox. Now wait again, in the background: $SELF --wait $2"
        exit 0 ;;
esac

if [ "${1:-}" = "--wait" ]; then
    [ -n "${2:-}" ] && [ -d "$2" ] || { echo "usage: run.sh --wait <run-dir>" >&2; exit 2; }
    watch "$(cd "$2" && pwd)"
fi

if [ $# -lt 2 ]; then
    echo "usage: run.sh <work-dir> <brief-file> [thread-id] [-- extra pflabs flags]" >&2
    echo "       run.sh --wait <run-dir> | --answer <run-dir> <text> | --say <run-dir> <text> | --stop <run-dir>" >&2
    exit 2
fi
WORK="$1"
if [ -f "$2" ]; then
    # The brief's folder is the run dir: inside the project (Claude Code may not write
    # outside it), out of git, and known to Claude before the run starts.
    BRIEF="$2"; RUN="$(dirname "$2")"; shift 2
    [ -d "$WORK" ] || { echo "FAIL work dir not found: $WORK"; exit 2; }
    # Only runs/ where it can be: the rest of a project's .pflabs/ (skills, agents, hooks,
    # .mcp.json) is the user's, and they may want it in git.
    case "$(cd "$RUN" && pwd)" in */.pflabs/runs/*) IGNORE='**/.pflabs/runs/' ;; *) IGNORE='.pflabs/' ;; esac
    EXCLUDE="$(git -C "$RUN" rev-parse --git-path info/exclude 2>/dev/null)"
    if [ -n "$EXCLUDE" ]; then
        case "$EXCLUDE" in /*) ;; *) EXCLUDE="$RUN/$EXCLUDE" ;; esac
        mkdir -p "$(dirname "$EXCLUDE")"
        grep -qxF "$IGNORE" "$EXCLUDE" 2>/dev/null || echo "$IGNORE" >> "$EXCLUDE"
    fi
else
    [ $# -ge 3 ] || { echo "FAIL brief file not found: $2" >&2; exit 2; }
    RUN="$2"; BRIEF="$3"; shift 3
fi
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
BRIEF="$(cd "$(dirname "$BRIEF")" && pwd)/$(basename "$BRIEF")"
if [ -e "$RUN/events.jsonl" ] || [ -e "$RUN/pid" ]; then
    echo "FAIL $RUN was used by an earlier run. Write the brief to a new folder, e.g. $(dirname "$RUN")/$(basename "$RUN")-2/brief.md"
    exit 2
fi
[ "$BRIEF" = "$RUN/brief.md" ] || cp "$BRIEF" "$RUN/brief.md"
# Old runs go: only ended ones (exit_code is written last), and only in our own folder.
case "$RUN" in */.pflabs/runs/*)
    find "$(dirname "$RUN")" -mindepth 2 -maxdepth 2 -type f -name exit_code -mmin +10080 2>/dev/null \
        | while IFS= read -r f; do
            old="$(dirname "$f")"; [ -f "$old/events.jsonl" ] && rm -rf "$old"
        done ;;
esac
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
echo "PFLabs started in $WORK; run dir: $RUN"
# Its own session, and not this script's child: a host that stops this script (and the
# process group or tree under it) leaves PFLabs running to the end of its --timeout.
# What PFLabs changed is taken as it ends, before anyone else edits the work dir.
# No Python caches from PFLabs' test runs: they are not the work, and cleaning them up
# cost a review step in most e2e runs (2026-12-16).
# Thinking is always medium here; the user's own level (/effort) is for their own chats.
INNER='self=$1; run=$2; work=$3; shift 3; echo $$ > "$run/pid"
export PFLABS_THINKING=medium PYTHONDONTWRITEBYTECODE=1 PYTEST_ADDOPTS="${PYTEST_ADDOPTS:+$PYTEST_ADDOPTS }-p no:cacheprovider"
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
