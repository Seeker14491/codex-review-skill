---
description: Send code changes from the current session to OpenAI Codex CLI for review. Codex reviews the diff for bugs, security, performance, and quality.
---

# Codex Code Review (Iterative)

Review code changes made in the current Claude Code session by sending them to OpenAI Codex. Claude and Codex iterate until the code passes review. Max 5 rounds.

Works on macOS, Linux and Windows. Run every command in this skill with the **Bash tool** (on Windows that is Git Bash, not PowerShell).

---

## When to Invoke

- When the user runs `/codex-review:code` after making code changes
- When the user wants Codex to review their implementation before committing

## Agent Instructions

When invoked, perform the following:

### Step 1: Set Up the Review ID and Paths

Generate a unique ID to avoid conflicts with other concurrent Claude Code sessions, and resolve a temp folder that Bash, Claude's Read/Write tools and Codex all see at the same path:

```bash
REVIEW_ID=$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')
REVIEW_DIR="${TMPDIR:-/tmp}"; REVIEW_DIR="${REVIEW_DIR%/}"
if command -v cygpath >/dev/null 2>&1; then REVIEW_DIR="$(cygpath -m "$REVIEW_DIR")"; fi
echo "REVIEW_ID=$REVIEW_ID"
echo "REVIEW_DIR=$REVIEW_DIR"
```

On Windows, `cygpath -m` turns Git Bash's temp folder into a drive path such as `C:/Users/<name>/AppData/Local/Temp`. Never use a bare `/tmp/...` path in this skill: Claude's Read/Write tools and the Windows `codex.exe` resolve it to a different folder than Git Bash does.

Shell variables do not carry over between Bash tool calls. In every later step, write the literal values printed above in place of `<REVIEW_ID>` and `<REVIEW_DIR>`. The review uses three files:

- `<REVIEW_DIR>/claude-code-<REVIEW_ID>.md`: the review request (changed files, intent, diff)
- `<REVIEW_DIR>/codex-prompt-<REVIEW_ID>.md`: the instructions for the current round
- `<REVIEW_DIR>/codex-code-review-<REVIEW_ID>.md`: Codex's reply for the current round

Also pick the sandbox, written as `<SANDBOX>` below: `workspace-write` by default, or `read-only` if the user's arguments include `read-only` (e.g. `/codex-review:code read-only`). The arguments may also name a model (see Step 4).

### Step 2: Gather Changed Files

Identify all files changed in the current session:

1. Run `git diff` (unstaged) and `git diff --cached` (staged) to get the full diff of changes.
2. Run `git diff --name-only` and `git diff --cached --name-only` to get the list of changed files.
3. Also check `git status` for any new untracked files that were created in this session.

If there are no changes detected, ask the user which files or changes they want reviewed.

### Step 3: Build Review Context

Write a review document to `<REVIEW_DIR>/claude-code-<REVIEW_ID>.md` with the Write tool, containing:

```markdown
# Code Review Request

## Changed Files
- [list of changed files with brief description of what each does]

## Intent
[Summarize the purpose of these changes based on the conversation context -- what was the user trying to accomplish?]

## Diff
[Full git diff output]

## New Files (if any)
[Full content of any newly created files not captured in the diff]
```

### Step 4: Initial Review (Round 1)

Write these instructions to `<REVIEW_DIR>/codex-prompt-<REVIEW_ID>.md` with the Write tool:

```text
Review the code changes described in the review request below. You can read the repository for context. Focus on:
1. Bugs - Logic errors, off-by-one, null/undefined issues, race conditions
2. Security - Injection, auth issues, secrets exposure, OWASP top 10
3. Performance - N+1 queries, unnecessary allocations, missing indexes
4. Error handling - Uncaught exceptions, missing validation, silent failures
5. Readability - Unclear naming, overly complex logic, missing context

You may run the test suite, linters or a build to confirm issues, but do not edit, create or delete any project files: report problems instead of fixing them.

For each issue found, specify:
- File and line number (or range)
- Severity: CRITICAL / WARNING / SUGGESTION
- What the problem is
- How to fix it

If the code is solid and ready to ship, end with: VERDICT: APPROVED
If changes are needed, end with: VERDICT: REVISE

=== REVIEW REQUEST ===
```

Then send the instructions followed by the review request to Codex CLI on stdin, in non-interactive mode (the trailing `-` makes Codex read its prompt from stdin). The lines around the `codex` call fingerprint the Git working tree, so you can tell whether Codex changed any files:

```bash
fp() { { git status --porcelain -uall; git diff; git diff --cached; } 2>/dev/null | git hash-object --stdin; }
BEFORE=$(fp)
cat "<REVIEW_DIR>/codex-prompt-<REVIEW_ID>.md" "<REVIEW_DIR>/claude-code-<REVIEW_ID>.md" \
  | codex exec -s <SANDBOX> -o "<REVIEW_DIR>/codex-code-review-<REVIEW_ID>.md" -
[ "$BEFORE" = "$(fp)" ] || { echo "WARNING: the working tree changed while Codex ran:"; git status --short; }
```

**Capture the Codex session ID** from the output line that says `session id: <uuid>`. Store this as `CODEX_SESSION_ID`. Use this exact ID to resume in later rounds (do NOT use `--last`, which would grab the wrong session if multiple reviews are running concurrently).

**Notes:**

- The prompt goes in on stdin rather than as a command-line argument, so quotes, backticks, `$` and newlines (common in diffs) reach Codex intact on every platform, and Codex never has to locate the temp files itself.
- Omit `-m` by default so Codex uses its own configured default model. If the user specifies a model (e.g., `/codex-review:code o4-mini`), add `-m <model>` to the command.
- `workspace-write` lets Codex run the test suite, linters and builds, which usually write caches or build output inside the repo. Codex still can't write outside the repo and temp folders, and network access stays off unless the user's Codex config turns it on. `read-only` blocks every write, so most test runs fail under it. Never use `danger-full-access`.
- Use `-o` to capture Codex's final message to a file for reliable reading.
- Run the command from the repository root so Codex can open the changed files for context.
- Do NOT pipe Codex's output through `tail` or any other filter — let the full output be visible so the user can see Codex's progress.
- Set a timeout of at least 10 minutes (600000ms) for the Bash tool call, as Codex reviews can take a while.

### Step 5: Read Review & Check Verdict

1. If the Codex command printed `WARNING: the working tree changed while Codex ran`, show the user what changed (`git status --short`, `git diff`) before going on, and don't build on or revert those changes without their OK: the next round's diff would otherwise include Codex's edits as if they were yours. Untracked files that a test run created (outside `.gitignore`) also trigger the warning; say so when that is all it is.
2. Read `<REVIEW_DIR>/codex-code-review-<REVIEW_ID>.md`
3. Present Codex's review to the user:

```
## Codex Code Review -- Round N

[Codex's feedback here, organized by severity]
```

4. Check the verdict:
   - If **VERDICT: APPROVED** -> go to Step 8 (Done)
   - If **VERDICT: REVISE** -> go to Step 6 (Fix & Re-submit)
   - If no clear verdict but no actionable issues -> treat as approved
   - If max rounds (5) reached -> go to Step 8 with remaining concerns noted

### Step 6: Fix the Code

Based on Codex's feedback:

1. **Apply fixes** -- address each CRITICAL and WARNING issue Codex raised. Actually edit the files to fix the problems.
2. For SUGGESTION items, apply them if they're clearly beneficial; otherwise note them for the user.
3. **Summarize** what you fixed:

```
### Fixes Applied (Round N)
- [File:line] [What was fixed and why]
```

4. Inform the user: "Sending updated code back to Codex for re-review..."

### Step 7: Re-submit to Codex (Rounds 2-5)

1. Regenerate the diff (`git diff` + `git diff --cached`) and rewrite `<REVIEW_DIR>/claude-code-<REVIEW_ID>.md` with it.
2. Overwrite `<REVIEW_DIR>/codex-prompt-<REVIEW_ID>.md` with:

```text
I've fixed the code based on your feedback. The updated review request is below.

Here's what I changed:
[List the specific fixes applied]

Please re-review. If the code is now solid and ready to ship, end with: VERDICT: APPROVED
If more changes are needed, end with: VERDICT: REVISE

=== REVIEW REQUEST ===
```

3. Resume the existing Codex session:

```bash
fp() { { git status --porcelain -uall; git diff; git diff --cached; } 2>/dev/null | git hash-object --stdin; }
BEFORE=$(fp)
cat "<REVIEW_DIR>/codex-prompt-<REVIEW_ID>.md" "<REVIEW_DIR>/claude-code-<REVIEW_ID>.md" \
  | codex exec resume <CODEX_SESSION_ID> -c sandbox_mode=<SANDBOX> -o "<REVIEW_DIR>/codex-code-review-<REVIEW_ID>.md" -
[ "$BEFORE" = "$(fp)" ] || { echo "WARNING: the working tree changed while Codex ran:"; git status --short; }
```

**Notes:**

- `codex exec resume` has no `-s` flag, so `-c sandbox_mode=<SANDBOX>` keeps the resumed session in the same sandbox as round 1, whatever the user's Codex config says.
- Older Codex releases reject `-o` on `resume`. If so, drop `-o` and read Codex's response from the command output instead.
- Do NOT pipe Codex's output through `tail` or any filter — show full output. Set a timeout of at least 10 minutes (600000ms).

Then go back to **Step 5** (Read Review & Check Verdict).

**Important:** If `resume <CODEX_SESSION_ID>` fails, fall back to a fresh `codex exec` call as in Step 4, with context about prior rounds included in the prompt file.

### Step 8: Present Final Result

Once approved (or max rounds reached):

```
## Codex Code Review -- Final

**Status:** Approved after N round(s)

**Files reviewed:**
- [list of files]

**Issues found and fixed:** X critical, Y warnings, Z suggestions

[Final Codex feedback]

---
**Code has been reviewed and approved by Codex. Ready to commit.**
```

If max rounds were reached without approval:

```
## Codex Code Review -- Final

**Status:** Max rounds (5) reached -- not fully approved

**Remaining concerns:**
[List unresolved issues with file:line references]

---
**Codex still has concerns. Review the remaining items and decide whether to proceed.**
```

### Step 9: Cleanup

```bash
rm -f "<REVIEW_DIR>/claude-code-<REVIEW_ID>.md" "<REVIEW_DIR>/codex-prompt-<REVIEW_ID>.md" "<REVIEW_DIR>/codex-code-review-<REVIEW_ID>.md"
```

## Rules

- Claude **actively fixes the code** based on Codex feedback between rounds -- not just relaying messages
- Use Codex's configured default model (omit `-m`). Accept model override from user arguments (e.g., `/codex-review:code o4-mini`) and pass it via `-m <model>`
- Run Codex in the `workspace-write` sandbox (or `read-only` when the user asks), never `danger-full-access`. Codex may run tests and other commands but must not edit project files; check the working-tree warning after every round
- Run the commands with the Bash tool (Git Bash on Windows), and use the `<REVIEW_DIR>` path from Step 1 everywhere, never a bare `/tmp` path
- Max 5 review rounds to prevent infinite loops
- Show the user each round's feedback and fixes so they can follow along
- Prioritize CRITICAL issues over WARNINGs over SUGGESTIONs
- If Codex CLI is not installed or fails, inform the user and suggest `npm install -g @openai/codex`
- If a fix would contradict the user's explicit requirements, skip it and note it for the user
- Do NOT commit changes -- leave that to the user
