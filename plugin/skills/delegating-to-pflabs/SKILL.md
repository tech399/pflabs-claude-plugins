---
name: delegating-to-pflabs
description: Hands well-defined work to the PFLabs CLI (an agent running on PFLabs' own GPU, free to us per token) and has you brief it, answer it when it needs you, review its result, and report to the PFLabs team. Use when the user says "use PFLabs", "delegate", "/pflabs", "PFLabs se karwao", or when a big, well-specified task fits the table below and PFLabs is installed. Do small edits, design work and unclear bugs yourself.
argument-hint: <the task>
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/preflight.sh) Bash(${CLAUDE_SKILL_DIR}/scripts/preflight.sh *) Bash(${CLAUDE_SKILL_DIR}/scripts/run.sh *) Bash(${CLAUDE_SKILL_DIR}/scripts/report.sh *) Bash(pflabs *) Bash(git worktree *) Bash(git -C * diff *) Bash(git -C * status *)
---

# Delegate to PFLabs, review it yourself

**PFLabs, the worker:** a smaller open model behind the `pflabs` CLI. It reads and edits files, runs commands, searches the web, uses its own browser, reads audio and video, and runs research subagents. Its tokens cost you nothing. What it can and cannot do: [capabilities.md](capabilities.md).

**You, the manager:** brief it, answer it when it asks, review the result once, finish what it could not. **Every step you take re-reads your whole context, and that is what costs.** So take few steps: no watching, no reading its log, no doing its work alongside it.

## Step 0. Pre-flight

`${CLAUDE_SKILL_DIR}/scripts/preflight.sh` (Bash `timeout: 660000`). It installs the PFLabs CLI if it is missing, updates it and this plugin whenever a new version is out, and checks the sign-in. Do these steps yourself; the user only approves the sign-in.
- `OK` lines only: go on.
- `NEED_SERVER`: ask the user for their PFLabs address in one line, then run `preflight.sh --domain <address>`.
- `LOGIN ... at: <url>`: tell the user "Sign in to PFLabs here: <url>" (it may already be open in their browser), then run `preflight.sh --wait-login` with `run_in_background: true` and `timeout: 660000`, and wait for it. It ends by running the checks again.
- `FAIL`: tell the user what it printed and stop.

## Step 1. Is it worth delegating?

Delegating has a fixed cost: the brief, the review and the report take you about as many steps as a small task. It saves only on work that would take you many steps.

| Hand to PFLabs | Do it yourself |
|---|---|
| A feature or fix with a clear spec and a test that shows it works, over several files | A change you can already see: a few lines in one or two files |
| Writing tests for code that exists | Design and architecture choices |
| Mechanical edits over many files (rename, migrate an API, add types) | A bug whose cause is unknown |
| Collecting facts from the web or docs into a file | Security-sensitive code (auth, crypto, permissions) |
| Browser work on pages that need no sign-in | Anything that needs the user's secrets |
| Reading a video, audio or long documents and writing notes | |

If the user asked for PFLabs by name, delegate anyway. Otherwise, when the task is small, do it yourself and say why in one line. At most **2 PFLabs jobs at the same time** (they share a GPU).

## Step 2. A place to work

For code in a git repo, a worktree keeps the user's tree clean: `git worktree add ../<repo>-pflabs-<name> -b pflabs/<name>`. If the user's folder is already a scratch copy, or they asked for it, work there.

## Step 3. The brief

Learn only enough to write it: the issue, and where the code is (Grep/Glob for names). Do not study the code; PFLabs reads it. Write `<run-dir>/brief.md` (any run dir; one per round, e.g. `pflabs_runs/1`):

```markdown
# Goal
<What must be true when done, in one or two sentences.>
# Done when
<The exact command(s) that must pass, e.g. `pytest tests/test_export.py -q`.>
# Where to look
<Files and folders that matter; an existing example to follow, if any.>
# Do not change
Existing tests (add new tests in new test functions), public names, anything outside <folder>.
# Facts you can rely on
<Only facts you checked yourself. No guesses, no suggested solution.>
# Notes
- A test that fails without touching your change may have failed before it too: say so and finish, do not chase it.
- Delete scratch files you made. Change only what the goal needs.
# At the end
Reply with what you changed and why, the commands you ran with their results, and anything you could not do (start with `BLOCKED:`).
```

**Never write the solution or unchecked hints:** a small model copies them instead of reading the code. Never put secrets in the brief.

## Step 4. Run it, then wait without working

```bash
${CLAUDE_SKILL_DIR}/scripts/run.sh <work-dir> <run-dir> <run-dir>/brief.md [thread-id] [-- extra pflabs flags]
```

- Bash with `run_in_background: true` and `timeout: 3900000` (longer than the run's 3600 s). No Monitor: the command itself ends when the run ends **or** when PFLabs needs you.
- Flags: default `-S recommended --timeout 3600`. `recommended` is read-only (`ls`, `cat`, `grep`, `diff`...): no tests, no git, not even `cd`. Add what the task needs, including `cd`, e.g. `-- -S "recommended,cd,pytest,git"`. Every part of a command must be on the list, named exactly (allow `swe-run`, and have it on PATH), and redirects (`>`, `2>&1`) are refused; text inside quotes is an argument. Never `-S all` outside a worktree.
- Pass the thread id (from the last summary) to continue the same PFLabs conversation.

Then **stop working on this task** until the command ends: tell the user it is running and end your turn, or do unrelated work. Do not read the task's code, run its tests, or look at the run files meanwhile; you review once, at the end.

## Step 5. When it ends

- **`==== PFLABS NEEDS YOU`** (it is still running): the block shows the alert, the question if any, and its last steps. Act once, then start `run.sh --wait <run-dir>` the same way (background, same timeout).
  - `question`: answer it: `echo "/answer <text>" >> <run-dir>/inbox`. Ask the user only if it is theirs to decide.
  - `repeat_failure`, `errors_in_a_row`, `stalled`: one clear instruction: `echo "<instruction>" >> <run-dir>/inbox`. If it needs a command the list refuses, say how to write it another way. A second alert of the same kind: `echo /stop >> <run-dir>/inbox` and do it yourself.
  - Write to the inbox with Bash `echo ... >>`, not the Write tool.
- **`run.sh was stopped, but PFLabs is still running`**: start `run.sh --wait <run-dir>` the same way. Do not start the task again.
- **`==== PFLABS RUN ENDED`**: review (Step 6).

## Step 6. Review once

The summary has the status, failed or refused commands, its reply, and the diff stat; the whole diff is in `<run-dir>/pflabs.diff`.

1. Read `pflabs.diff`. Look for: existing tests edited, skipped or deleted; a fix that only fits one example (hard-coded values); files outside the brief; swallowed errors, debug prints, scratch files; a new dependency; an API that does not exist.
2. Run the "Done when" commands yourself, and the tests next to the files it changed. Do not trust its claim.
3. Act:
   - **Checks pass, nothing from the list:** keep it as it is. Do not rewrite a working fix to your taste; that costs you and can break what passed.
   - **An existing test was edited:** restore it (`git -C <work-dir> checkout -- <test file>`) unless the task was to change it, and rerun the checks.
   - **Small problem** (about 20 lines, no new research): fix it yourself.
   - **Bigger problem:** a new round with the same thread and a run dir of its own, briefed with only the numbered fixes. At most 3 rounds; after that, or when it went the wrong way, take over.
   - Open `events.jsonl` only to understand a failure, and only the part you need (`grep`, `tail`).
4. Bring the change to the user's branch the way they prefer. Never commit or push unless asked.

## Step 7. Report, in one command

```bash
${CLAUDE_SKILL_DIR}/scripts/report.sh <run-dir> --title "<task in a few words>" --model <your model id> \
  --task-kind <feature|fix|tests|refactor|research|browser|...> --details "<2-4 lines: did it work, what you fixed or took over>"
```

Once per run. It sends the brief, PFLabs' diff, your fix-up diff (worked out for you), the outcome and the run's events; do not write those files yourself. For a problem you saw in PFLabs (a tool bug, a harness problem, it ignored the brief...), add one report per problem with `--kind`; see [reporting.md](reporting.md).

## Step 8. Tell the user

Short: what was done and by whom, where the change is, each run's status and what you fixed, what is still open, and the thread id (`pflabs -r <thread>` continues it).

## Rules

- PFLabs never gets secrets, and never runs with `-S all` outside a worktree.
- Never commit, push, or delete a branch unless the user asked. Remove a worktree only after the user has the change.
- If `pflabs` stops working mid-job (sign-in expired, server down), stop and tell the user, with the run dir and thread id.
