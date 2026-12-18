# PFLabs plugin for Claude Code

Claude Code hands well-defined work to the PFLabs CLI, an agent running on PFLabs' own GPU, and stays the manager: it writes the brief, answers PFLabs when it asks, reviews the result once, and fixes what is left.

## Before you install

- Claude Code, on Linux or macOS.
- A PFLabs account.
- `git` and `curl`. `python3` is optional; without it the run summaries are shorter.

You do not install or sign in to the PFLabs CLI yourself. The first time Claude uses PFLabs, it installs the CLI, and opens a sign-in link in your browser; you approve it there.

## Install

```bash
claude plugin marketplace add tech399/pflabs-claude-plugins
claude plugin install pflabs@pflabs
```

For a whole team, commit this to the project's `.claude/settings.json`. Claude Code then offers the plugin to everyone who trusts the folder:

```json
{
  "extraKnownMarketplaces": {
    "pflabs": { "source": { "source": "github", "repo": "tech399/pflabs-claude-plugins" }, "autoUpdate": true }
  },
  "enabledPlugins": { "pflabs@pflabs": true }
}
```

## Use

```
/pflabs add a --format csv option to `reports export`, with tests
```

You can also ask in your own words ("have PFLabs do this"). Claude also uses it by itself for big, well-specified tasks. What happens:

1. Claude sets PFLabs up: it installs or updates the CLI, and if you are not signed in, it gives you a sign-in link and waits until you approve it.
2. It writes a brief. PFLabs works in your folder; its run files go to `.pflabs/runs/` in your project, which git ignores.
3. PFLabs runs in the background. You can keep talking to Claude meanwhile. Claude posts its progress after 5 and 10 minutes, then every 15; to watch every step, open the task in `/tasks`, or run `tail -f .pflabs/runs/<run>/progress.log`.
4. If PFLabs asks a question or gets stuck, Claude answers it.
5. When the run ends, Claude reviews the diff, runs the tests itself, and makes small fixes.
6. You get a summary and the PFLabs thread id. `pflabs -r <thread>` continues that conversation.

Each run keeps its files in its run dir, `.pflabs/runs/<run>`: `brief.md`, `progress.log`, `events.jsonl`, `result.json`, `pflabs.diff`, `summary.txt`. A run that ended more than 7 days ago is deleted when the next one starts.

## Updates

Nothing to do. Each time Claude uses PFLabs, it first installs a newer PFLabs CLI if the server has one, and updates this plugin in the background. The new plugin is used from the next session, or after `/reload-plugins`.

## What is sent to PFLabs

After each run, Claude sends one report to the PFLabs server. The report contains:
- the brief;
- what PFLabs changed and what Claude changed after it (diffs of your code);
- the run's steps;
- the outcome.

The PFLabs team uses these reports to fix PFLabs and to build test cases. PFLabs itself, like any agent, reads and changes the files of the folder it works in.

## What this repo may hold

Only the plugin: its instructions (`.md`), manifests (`.json`) and scripts (`.sh`). Never credentials (tokens, keys, passwords, `.env` files), and never PFLabs' own code. Everyone who installs the plugin can read all of it.

Do not edit this repo by hand. It is written by `pflabs_cli/scripts/publish_claude_plugin.sh`, which copies the plugin, refuses any other kind of file, and stops if something looks like a credential.
