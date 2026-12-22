<div align="center">

# codex-review

**Let Claude and Codex review each other's work.**

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Claude Code Plugin](https://img.shields.io/badge/Claude_Code-Plugin-blueviolet)](https://code.claude.com/docs/en/plugins)
[![OpenAI Codex](https://img.shields.io/badge/OpenAI-Codex_CLI-412991)](https://github.com/openai/codex)
[![Blog Post](https://img.shields.io/badge/Blog-Read_the_story-orange)](https://aseemshrey.in/blog/claude-codex-iterative-plan-review/)

---

A Claude Code plugin that sends your plans and code to OpenAI Codex CLI for **iterative, multi-round review**. Claude and Codex go back-and-forth — fixing, refining, and improving — until Codex approves.

[Installation](#installation) · [Usage](#usage) · [How It Works](#how-it-works) · [Configuration](#configuration)

</div>

> **Fork of [LuD1161/codex-review-skill](https://github.com/LuD1161/codex-review-skill)** that also works on Windows (Git Bash), runs Codex in **Approve for me** mode instead of `read-only` so it can run your tests, and hands any command Codex still can't run back to Claude.

## Skills

| Skill | What it does |
|:--|:--|
| `/codex-review:plan` | Review an implementation plan. Claude revises based on Codex feedback until approved. |
| `/codex-review:code` | Review code changes from the current session. Claude fixes issues until approved. |
| `/codex-review:batch` | Review all the commits that piled up on `dev`, fix what Codex finds, then fast-forward `master`. |

## How It Works

<p align="center">
<img src="https://aseemshrey.in/static/a82ed27bb0a18671cbf0f78bb4a0826b/3ed24/codex-review-loop.png" alt="Codex Review Loop" width="600" />
</p>

## Prerequisites

- [**Claude Code**](https://docs.anthropic.com/en/docs/claude-code) — installed and authenticated
- [**OpenAI Codex CLI**](https://github.com/openai/codex) — `npm install -g @openai/codex`
- **OpenAI API key** — configured for Codex
- **Windows only:** [Git for Windows](https://git-scm.com/download/win), so Claude Code's Bash tool runs in Git Bash

## Installation

**Quick install** (run inside Claude Code):

```
/plugin marketplace add Seeker14491/codex-review-skill
/plugin install codex-review@codex-review-marketplace
```

**Local / development**

```bash
claude --plugin-dir /path/to/codex-review-skill
```

## Usage

### Review a plan

```
/codex-review:plan
```

Send your implementation plan to Codex. Claude automatically revises the plan based on feedback until Codex approves.

### Review code changes

```
/codex-review:code
```

Gather the git diff from your session and send it to Codex. Claude automatically fixes issues Codex finds, tests the fixes, and pushes back on findings it thinks are wrong. Later rounds send only what changed since the last one.

Only critical issues and warnings hold up approval. Suggestions are listed for you.

### Review a batch of commits

```
/codex-review:batch
```

For when reviewing every commit would slow you down. Claude commits to `dev` as it works, and `master` (or `main`) marks how far Codex has reviewed. This reviews everything in between in one go, commits the fixes to `dev`, and fast-forwards `master` once Codex approves. It's all local: no pull requests, no remote needed, and nothing is pushed.

To use other branches, name them: `/codex-review:batch review feature-x against main`. In a repository with no `dev` branch, it offers to set the workflow up.

### While a review runs

Every review runs in the background, so it can take longer than 10 minutes. Leave the project's files alone until Codex is done. If Codex fails or gives no verdict, nothing is reported as approved.

To notice changes, the skills take snapshots of your files, including untracked ones that aren't ignored. These stay in your local `.git` folder until Git cleans them up, and are never pushed.

### Override the model

All skills accept a model argument:

```
/codex-review:plan o4-mini
/codex-review:code o4-mini
```

### Keep Codex read-only

By default Codex may run your tests and builds. To block every write instead, add `read-only` (on its own or after a model name):

```
/codex-review:code read-only
/codex-review:plan o4-mini read-only
```

### Commands Codex can't run

Codex runs with `--approve-for-me`: it works in the `workspace-write` sandbox (no network), and Codex's own reviewer agent decides on anything beyond that. When a command is still blocked, Codex lists it under **Commands for Claude** and can answer `VERDICT: NEEDS_COMMANDS`. Claude then decides, command by command:

- **runs it** when it's an ordinary review step inside the repo (tests, a build, installing the project's dependencies, a read-only lookup). Claude Code's own permissions still apply;
- **asks you** when Codex's reviewer denied it, or it reaches outside the repo, publishes or deploys, touches credentials, or deletes data;
- **skips it** when the review doesn't need it.

The results go back to Codex in the next round.

## Configuration

| Option | Default | Description |
|:--|:--|:--|
| Model | Your Codex CLI's default | Override per-invocation via arguments |
| Max rounds | `5` | Prevents infinite review loops |
| Permissions | `--approve-for-me` | `workspace-write` sandbox (tests and builds inside the repo, no network), with Codex's reviewer agent deciding on anything beyond it. Codex is told not to edit project files, and Claude warns you if any change while it runs. Pass `read-only` to block all writes |

## Project Structure

```
codex-review-skill/
├── .claude-plugin/
│   └── plugin.json          # Plugin manifest
├── skills/
│   ├── plan/
│   │   └── SKILL.md         # Plan review skill
│   ├── code/
│   │   ├── SKILL.md         # Code review skill
│   │   └── scripts/
│   │       └── codex-review.sh  # Diffs, snapshots and Codex runs, for all three
│   └── batch/
│       └── SKILL.md         # Batch review of committed work
├── LICENSE
└── README.md
```

## Contributing

PRs welcome! If you have ideas for new review skills or improvements to the review prompts, open an issue or submit a pull request.

## License

[MIT](LICENSE)

---

<div align="center">
<sub>Built with Claude Code + OpenAI Codex — because two heads are better than one.</sub>
</div>
