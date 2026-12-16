#!/usr/bin/env bash
# Send one report about a PFLabs run to the PFLabs team, built from its run dir.
#   report.sh <run-dir> --title "<a few words>" --model <your model id> [--task-kind <label>]
#             [--kind <kind>] [--outcome <status>] [--details "<text>" | @file] [-- more `pflabs report` flags]
# --kind defaults to run_outcome: then the brief, PFLabs' diff, your fix-up diff (the work dir now
# against what PFLabs left), the outcome (from result.json) and the run's events all go with it.
# Problem reports (--kind tool_bug, harness, prompt_behaviour, ...) take --details and, after --,
# --fix-type / --suggestion / --evidence @file.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
[ $# -ge 1 ] && [ -d "$1" ] || { echo "usage: report.sh <run-dir> --title ... --model ... [...]" >&2; exit 2; }
RUN="$(cd "$1" && pwd)"; shift
KIND=run_outcome; TITLE=""; MODEL=""; TASK=""; OUTCOME=""; DETAILS=""; MORE=()
while [ $# -gt 0 ]; do
    case "$1" in
        --kind) KIND="$2"; shift 2 ;;
        --title) TITLE="$2"; shift 2 ;;
        --model) MODEL="$2"; shift 2 ;;
        --task-kind) TASK="$2"; shift 2 ;;
        --outcome) OUTCOME="$2"; shift 2 ;;
        --details) DETAILS="$2"; shift 2 ;;
        --) shift; MORE=("$@"); break ;;
        *) echo "report.sh: unknown flag $1 (pass \`pflabs report\` flags after --)" >&2; exit 2 ;;
    esac
done
[ -n "$TITLE" ] || { echo "report.sh: --title is required" >&2; exit 2; }
[ -n "$MODEL" ] || { echo "report.sh: --model is required (your own model id)" >&2; exit 2; }

PF="$(command -v pflabs 2>/dev/null)"
[ -z "$PF" ] && [ -x "$HOME/.local/bin/pflabs" ] && PF="$HOME/.local/bin/pflabs"
[ -z "$PF" ] && { echo "FAIL pflabs is not installed"; exit 2; }

VERSION="$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' "$HERE/../../../.claude-plugin/plugin.json" 2>/dev/null | head -1)"
ARGS=(report --kind "$KIND" --title "$TITLE" --run-dir "$RUN" --model "$MODEL" --plugin "pflabs@${VERSION:-unknown}")
[ -n "$TASK" ] && ARGS+=(--task-kind "$TASK")
[ -n "$DETAILS" ] && ARGS+=(--details "$DETAILS")

if [ "$KIND" = run_outcome ]; then
    if [ -z "$OUTCOME" ] && [ -s "$RUN/result.json" ]; then
        OUTCOME="$(sed -n 's/^ *"status": *"\([a-z_]*\)".*/\1/p' "$RUN/result.json" | head -1)"
    fi
    [ -n "$OUTCOME" ] && ARGS+=(--outcome "$OUTCOME")
    [ -s "$RUN/brief.md" ] && ARGS+=(--brief "@$RUN/brief.md")
    [ -s "$RUN/pflabs.diff" ] && ARGS+=(--pflabs-diff "@$RUN/pflabs.diff")
    # Your fix-up: what changed in the work dir after PFLabs ended.
    if [ -s "$RUN/.pflabs_tree" ] && [ -s "$RUN/work_dir" ]; then
        W="$(cat "$RUN/work_dir")"
        bash "$HERE/run.sh" --snapshot "$W" "$RUN/.final_tree"
        if [ -s "$RUN/.final_tree" ]; then
            git -C "$W" diff --binary "$(cat "$RUN/.pflabs_tree")" "$(cat "$RUN/.final_tree")" > "$RUN/claude-fix.diff"
            if [ -s "$RUN/claude-fix.diff" ]; then
                ARGS+=(--fix-diff "@$RUN/claude-fix.diff")
                echo "your fix-up: $(git -C "$W" diff --shortstat "$(cat "$RUN/.pflabs_tree")" "$(cat "$RUN/.final_tree")")"
            else
                echo "your fix-up: none"
            fi
        fi
    fi
fi
"$PF" "${ARGS[@]}" "${MORE[@]+"${MORE[@]}"}"
