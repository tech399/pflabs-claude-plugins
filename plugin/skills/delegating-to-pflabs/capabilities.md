# What PFLabs can and cannot do

PFLabs is an agent on PFLabs' own GPU, reached through the `pflabs` CLI. Its model is a smaller open model: on SWE-bench Verified (mini) it solves about two thirds of the tasks, close to GPT-5-mini and a few points under the large closed models. It follows a clear brief well and copies hints literally.

## Tools it has

| Area | What it can do |
|---|---|
| Files | Read, write, edit, delete, list, glob, grep (plain text and regex in one pass) in the work folder |
| Reading | Images, PDFs and office documents; audio as a transcript; video as frame sheets plus the speech as text |
| Shell | Commands from the allow-list (`-S`), long ones in the background with their output read later. Every part of a command must be on the list; redirects are never allowed with a list |
| Web | Web search and reading pages |
| Browser | Its own browser (headless): opens pages, clicks, types, fills forms in one step, reads the page back. **No sign-in in headless runs**: the sign-in hand-over needs a person at the PFLabs app |
| Subagents | Up to 10 read-only subagents at once: `explore` (search the code) and `research` (search the web) |
| Code mode | Runs short Python scripts on the machine to process data |
| Connectors | MCP connectors the user set up in PFLabs (`pflabs` → `/connectors`) |
| Skills | Built-in skills (planning, running tests, finishing work, browser use, UI libraries) and the user's skills in `~/.pflabs/skills` (it does **not** read Claude plugins' skills) |
| Questions | Can ask a question; in a run with `--run-dir` it waits for `/answer` in the inbox |

## Where it is weaker

- Unclear bugs and open-ended design: it guesses and stops early.
- Long chains of reasoning across many files without tests to check against.
- Pages behind sign-in, CAPTCHAs, payments.
- When the GPU is busy, it is slower: a run can take minutes before its first step.

## How it is run

- `pflabs -n "<task>" --run-dir DIR` runs one task without a person and writes the run's files (the `run.sh` script does this):
  - `DIR/events.jsonl`: every step, with long answers kept whole in `DIR/results/`;
  - `DIR/result.json`: status, reply, files changed, commands with exit codes (or why one was not run), counts, alerts;
  - `PFLABS-ALERT <kind> <text>` lines on stderr when something needs you;
  - `DIR/inbox`: a line steers the run, `/answer <text>` answers its question, `/stop` stops it.
- Exit codes: `0` done, `1` error, `124` time limit, `130` stopped.
- `pflabs -r <thread> -n "<message>" --run-dir DIR` continues the same conversation.
- `pflabs report ...` sends a report to the PFLabs team (see reporting.md).
