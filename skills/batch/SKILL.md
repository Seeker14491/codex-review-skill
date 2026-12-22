---
description: Review a batch of already-committed work with OpenAI Codex CLI -- every commit on the work branch (dev) that the reviewed branch (master or main) doesn't have yet. Fixes what Codex finds, commits the fixes, then fast-forwards the reviewed branch. Use when the user asks to review the dev branch, or the unreviewed commits, with Codex.
---

# Codex Batch Review

Claude commits to a **work branch** without waiting for a review. Later, this skill reviews everything that has piled up in one go. A **reviewed branch** marks how far Codex has got, and moves forward only when Codex approves:

```
master          dev
  |              |
  A --- B --- C --- D      B, C and D are waiting for review
```

Everything is local: no pull request, no remote, and this skill never pushes.

The review loop is the one in the `code` skill. **Read `${CLAUDE_SKILL_DIR}/../code/SKILL.md` first** and follow it, except where the steps below say otherwise. In particular, its "Do NOT commit changes" rule doesn't apply here: Step 5 says when to commit.

`<SCRIPT>` in that file, and below, is `${CLAUDE_SKILL_DIR}/../code/scripts/codex-review.sh`.

## Step 1: Find the Unreviewed Commits

- **Work branch:** the one the user named, otherwise `dev`.
- **Reviewed branch:** the one the user named, otherwise `master`, or `main` if there is no `master`.

Ask the user which branches to use if either one doesn't exist, or if the branch checked out now is neither of them. If there's no work branch yet, see "First Time in a Repository".

If the reviewed branch is checked out and the working tree is clean, switch to the work branch. Then, with the real names in place of `dev` and `master`:

```bash
WORK=dev; REVIEWED=master
git status --short
echo "BASE_SHA=$(git rev-parse "$REVIEWED")"
echo "START_SHA=$(git rev-parse "$WORK")"
git merge-base --is-ancestor "$REVIEWED" "$WORK" && echo "can fast-forward" || echo "DIVERGED"
git log --oneline --reverse "$REVIEWED..$WORK"
git diff --stat=200 "$REVIEWED" "$WORK"
```

Stop and talk to the user if:

- **There are uncommitted changes.** Ask whether to commit them first, so they're part of this review. Don't stash or discard them.
- **It says `DIVERGED`.** The reviewed branch has commits the work branch doesn't. Show them (`git log --oneline dev..master`) and ask how to bring the branches back together.
- **There are no commits to review.** Say so; there's nothing else to do.
- **One of the changed files looks like it holds secrets**, such as a `.env` file or a private key. The review would send it to OpenAI, and the secret would stay in the branch's history. Name the file (don't open it) and ask how to handle it.

Otherwise, tell the user which commits are about to be reviewed and carry on. Write the literal `BASE_SHA` and `START_SHA` values wherever the later steps use them.

## Step 2: Build the Review Request

Do Step 1 of the `code` skill (review ID, paths, permission flags). Then, in place of its Steps 2 and 3, build the request from the commits. Run this and every later command from the repository root:

```bash
{
  echo "# Batch review of committed work"
  echo; echo "## Commits, oldest first"
  git log --reverse --stat --format='%n### %h %s%n%b' <BASE_SHA>..<START_SHA>
  echo; echo "## Combined diff"
  bash "<SCRIPT>" diff <BASE_SHA> <START_SHA> --all
} > "<REVIEW_DIR>/claude-code-<REVIEW_ID>.md"
```

Oversized files, such as lock files, are left out one by one, with a note that tells Codex how to read them.

## Step 3: Run the First Round

Do Step 4 of the `code` skill, with `<START_SHA>` as its `<TREE>`, adding this to the prompt just before `=== REVIEW REQUEST ===`:

```text
This is a batch of commits that are already on the branch. The commit messages say what each one was meant to do. Judge the code as it stands after the last commit: don't report a problem that a later commit in the batch already fixed. Look especially for places where the commits don't fit together. For each issue, name the commit it came from.
```

## Step 4: Fix and Re-review

Do Steps 5 to 7 of the `code` skill, with these differences:

- **Keep the fixes uncommitted until Codex approves**, so they end up in one commit.
- If resuming the Codex session fails and you start a fresh one, send the Step 2 request followed by all the fixes so far. `<TREE>` comes from `bash "<SCRIPT>" changes <START_SHA>`:

```bash
{ echo; echo "# Fixes on top of those commits"; echo; bash "<SCRIPT>" diff <START_SHA> <TREE> <FILES>; } >> "<REVIEW_DIR>/claude-code-<REVIEW_ID>.md"
```

## Step 5: Commit the Fixes and Move the Reviewed Branch

**Only do this when the last round result said `VERDICT=APPROVED`.** Codex must have seen everything that goes in: if you changed any code after the approved round, run another round first. Leave leftover suggestions for the user instead of adding them now.

1. Check that nobody committed to the work branch during the review: `git rev-parse HEAD` should still print `START_SHA`.
2. If there are fixes, stage exactly the files you changed (`git --literal-pathspecs add -- <files>`, including new ones) and commit them on the work branch as one commit. Follow the repository's commit message style, and say in the message that the fixes come from a Codex review and what they fix.
3. If you made a fix commit, check that it holds exactly what Codex approved. `<APPROVED_TREE>` is the `TREE` value from the approved round's result:

```bash
echo "In the commit:"; git diff --no-renames --name-only <START_SHA> HEAD
echo "Different from what Codex approved:"; git diff --no-renames --name-only <APPROVED_TREE> HEAD
```

   - **The first list** may only name files whose changes you sent to Codex. The snapshot also holds files you left out of the requests, such as output from a test run, so the second list doesn't show one that got into the commit by mistake. Take it out, amend the commit and check again.
   - **The second list** may only name files you left out of the requests. If it names a fix you forgot to stage, add it, amend the commit and check again. If a commit hook changed the code (a formatter, for example), Codex hasn't seen that, so don't move the reviewed branch yet:
     1. Some hooks change only the commit and leave the old version on disk. If `git status --short` still lists files from the first list, check that they hold nothing but the version Codex approved. This must print nothing; if it prints a file, somebody has edited it since, so leave everything as it is and ask the user:

        ```bash
        git --literal-pathspecs diff --name-only <APPROVED_TREE> -- <files>; git diff --cached --name-only
        ```

        Then bring those files in line with the commit: `git --literal-pathspecs restore --source=HEAD -- <files>`.
     2. Run another round as in Step 7 of the `code` skill, with `<APPROVED_TREE>` as `<LAST_TREE>`. The hook's changes are what it sends.
     3. Once Codex approves, repeat this check with the new round's `TREE`.

4. Fast-forward the reviewed branch to the exact commit that was reviewed: the fix commit, or `START_SHA` if there were no fixes.

```bash
git fetch . "<COMMIT_SHA>:refs/heads/<REVIEWED_BRANCH>"
git log --oneline -1 <REVIEWED_BRANCH>
```

`git fetch .` only ever fast-forwards, and it refuses if the branch is checked out in another worktree. If it refuses, tell the user why. Never force it, and never push.

**If the work branch moved during the review**, the new commits haven't been reviewed:

- With no fixes to commit, still move the reviewed branch to `START_SHA`. The newer commits wait for the next batch.
- With fixes to commit, commit them on top but leave the reviewed branch where it is (skip items 3 and 4), and tell the user that the next batch will cover everything.

**If Codex didn't approve** (5 rounds reached, Codex kept failing or gave no verdict, or the user decided against a fix Codex insists on), leave the fixes uncommitted and the reviewed branch where it is. List what's unresolved and ask the user whether to commit the fixes and move the reviewed branch anyway.

## Step 6: Report and Clean Up

Do Step 9 of the `code` skill, then report:

```
## Codex Batch Review -- Final

**Status:** [Approved after N round(s) / Not approved / Not reviewed, because Codex failed]

**Commits reviewed:** [number, with the first and last short SHA and subject]

**Issues found and fixed:** X critical, Y warnings, Z suggestions
- [what was wrong and what changed, one line each]

**Not changed:** [findings you or the user decided against, and why, or "none"]

**Branches:** [fix commit, if any, and where the reviewed branch is now]
```

## First Time in a Repository

If the work branch doesn't exist, offer to set the workflow up:

1. Create it from the reviewed branch: `git switch -c dev`.
2. Add this to the project's `CLAUDE.md`, so later sessions commit to the right branch:

```markdown
## Commits and review

- Commit to `dev`, never directly to `master`.
- Don't run a Codex review for each commit. `/codex-review:batch` reviews the unreviewed commits later and fast-forwards `master`.
```

Do both only with the user's OK, and use their branch names. There's nothing to review yet, so stop there.
