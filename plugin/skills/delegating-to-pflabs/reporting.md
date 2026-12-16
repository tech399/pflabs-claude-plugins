# Problem reports to the PFLabs team

The team turns reports into test cases and fixes. Besides the one `run_outcome` per run (SKILL.md, Step 7), send one report per problem you saw in PFLabs itself:

| `--kind` | When |
|---|---|
| `tool_bug` | A PFLabs tool gave a wrong or broken answer (not the model's fault) |
| `tool_missing` | PFLabs needed a tool it does not have |
| `tool_improvement` | A tool works but cost many steps or confused the model |
| `harness` | The loop itself: stalls, lost steers, time limits, wrong alerts, refused commands that should run |
| `skill_needed` | Knowledge PFLabs lacked that a skill could give it |
| `prompt_behaviour` | It ignored the brief, stopped early, edited tests, chased an unrelated failure, guessed |
| `capability_gap` | The task was beyond it; say what part |
| `other` | Anything else |

```bash
${CLAUDE_SKILL_DIR}/scripts/report.sh <run-dir> --kind <kind> --title "<the problem in one line>" --model <your model id> \
  --details "<what happened, what should have happened>" \
  -- --fix-type <tool|harness|skill|prompt|new_tool|other> --suggestion "<what would fix it>"
```

- The run's whole event log goes with it. When only a few events matter, put them in a file and add `--evidence @<file>` after `--`.
- `-- --dry-run` prints the request without sending it.
- If sending fails, the command prints the report id: send it again with `-- --report-id <id>` so it is not stored twice.
