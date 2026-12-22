#!/usr/bin/env bash
# Helper for the codex-review skills. Run it from inside the repository (`run` also works outside one):
#
#   codex-review.sh changes [<from>]                    list what changed since <from> (default: HEAD)
#   codex-review.sh diff <from> <to> --all              print a diff, leaving out oversized files
#   codex-review.sh diff <from> <to> <path>...          the same, for these files only
#   codex-review.sh run <reply-file> <tree> <command>   run one review round; the prompt comes from stdin
#
# A TREE is a snapshot of the working tree: the ID of a Git tree object that holds every tracked file
# and every untracked file that isn't ignored. Taking one doesn't touch the index or any branch. The
# files' contents stay in the local .git folder as unreachable objects, like those of a dropped stash,
# until Git's own cleanup (git gc) removes them.
#
# <tree> is the TREE that the review request was built from. `run` refuses to start if the files have
# changed since. For a review that isn't about the files (a plan), pass - instead.
#
# Works with Bash 3.2 (macOS) and Git Bash (Windows).

set -u

MAX_FILE_BYTES=100000   # a file whose own diff is bigger than this is left out
MAX_TOTAL_BYTES=500000  # once the whole diff would pass this, further files are left out
MAX_SECONDS=3600        # Codex can wait forever for a lost network connection

die() { echo "codex-review.sh: $*" >&2; exit 2; }

# Print the ID of a tree object that matches the working tree.
snapshot() (
  index=$(git rev-parse --git-path index) && git_dir=$(git rev-parse --absolute-git-dir) || exit 1
  export GIT_INDEX_FILE="$git_dir/codex-review-index.$$"
  trap 'rm -f "$GIT_INDEX_FILE" "$GIT_INDEX_FILE.lock"' EXIT
  # Start from the real index so that Git only re-reads changed files. -p matters: Git compares the
  # index's own timestamp with each file's to notice edits made right after the index was written.
  if [ -f "$index" ]; then cp -p "$index" "$GIT_INDEX_FILE" || exit 1; fi
  cd "$(git rev-parse --show-toplevel)" || exit 1
  # Git's warnings don't matter here, but its reason for failing does.
  if ! output=$(git add -A 2>&1); then echo "$output" >&2; exit 1; fi
  git write-tree
)

# Print a fingerprint of what's staged.
staged() { git ls-files --stage -z 2>/dev/null | git hash-object --stdin; }

list_changes() {
  local from=${1:-} tree
  if [ -z "$from" ]; then
    # In a repository without commits, compare with the empty tree.
    from=$(git rev-parse -q --verify HEAD) || from=$(git hash-object -t tree --stdin </dev/null)
  fi
  tree=$(snapshot) || die "couldn't take a snapshot of the working tree"
  echo "FROM=$from"
  echo "TREE=$tree"
  # Without rename detection, both names of a renamed file are listed, so both can be picked for review.
  git diff --no-ext-diff --no-color --no-renames --name-status "$from" "$tree" || exit
  echo "Untracked, not ignored:"
  git ls-files --others --exclude-standard --full-name -- "$(git rev-parse --show-toplevel)"
}

print_diff() {
  [ $# -ge 3 ] || die "usage: diff <from> <to> --all, or diff <from> <to> <path>..."
  local from=$1 to=$2 selection=
  shift 2
  if [ "$1" = --all ]; then shift; else selection=" --$(printf ' %q' "$@")"; fi
  set -o pipefail
  # Literal, because names such as app/[id]/page.tsx would otherwise match other files too. The
  # commands in the notes keep to the selected files, so they don't point Codex at the others.
  git --literal-pathspecs diff --no-ext-diff --no-color --submodule=short "$from" "$to" -- ${1+"$@"} |
    LC_ALL=C \
      READ_ONE="git --literal-pathspecs diff $from $to -- <path>" \
      LIST_ALL="git --literal-pathspecs diff --name-only $from $to$selection" \
      awk -v max_file="$MAX_FILE_BYTES" -v max_total="$MAX_TOTAL_BYTES" '
      function finish_file(  i, note) {
        if (!lines) return
        if (size > max_file) {
          note = line[1] "\n[" size " bytes of diff left out. Read them with: " ENVIRON["READ_ONE"] "]"
          size = length(note) + 1
        }
        if (total + size > max_total) {
          skipped++
        } else {
          if (note) print note
          else for (i = 1; i <= lines; i++) print line[i]
          total += size
        }
        lines = 0; size = 0
      }
      /^diff --git / { finish_file() }
      { size += length($0) + 1; if (!lines || size <= max_file) line[++lines] = $0 }
      END {
        finish_file()
        if (skipped) {
          print "[The diffs of " skipped " more files are left out, because the whole diff is too big."
          print "List every file in this review with: " ENVIRON["LIST_ALL"]
          print "Read the ones missing above with: " ENVIRON["READ_ONE"] "]"
        }
      }'
}

# Run a command with a time limit where the system has a tool for that (macOS has none by default).
limited() {
  if command -v timeout >/dev/null 2>&1; then timeout -k 30 "$MAX_SECONDS" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout -k 30 "$MAX_SECONDS" "$@"
  else "$@"
  fi
}

# Print the verdict if the last non-blank line of the reply is one, allowing Markdown around it.
read_verdict() {
  local md='[[:space:]*_#>`]*'
  grep -v '^[[:space:]]*$' "$1" | tail -n 1 |
    sed -nE "s/^${md}VERDICT:${md}(APPROVED|REVISE|NEEDS_COMMANDS)${md}[.]?${md}\$/\\1/p"
}

run_round() {
  [ $# -ge 3 ] || die "usage: run <reply-file> <tree, or -> <codex command>"
  local reply=$1 expected=$2 head_before head_after staged_before before after status verdict
  shift 2
  rm -f -- "$reply" || die "couldn't delete the previous reply: $reply"
  head_before=$(git rev-parse -q --verify HEAD 2>/dev/null)
  staged_before=$(staged)
  if [ "$expected" = - ]; then
    before=$(snapshot 2>/dev/null) || before=
  else
    expected=$(git rev-parse -q --verify "$expected^{tree}") || die "not a tree or commit: $expected"
    before=$(snapshot) || die "couldn't take a snapshot of the working tree, so Codex wasn't started"
    if [ "$before" != "$expected" ]; then
      git diff --no-ext-diff --no-color --stat "$expected" "$before" >&2
      die "these files changed after the review request was built, so Codex wasn't started. Build it again."
    fi
  fi

  limited "$@"
  status=$?

  echo
  echo "=== Round result ==="
  if [ "$status" -ne 0 ]; then
    [ "$status" -ne 124 ] || echo "Codex was stopped after $MAX_SECONDS seconds."
    echo "REVIEW FAILED: Codex exited with status $status. There is no review to act on."
  elif ! grep -q '[^[:space:]]' "$reply" 2>/dev/null; then
    echo "REVIEW FAILED: Codex exited normally but wrote no reply to $reply."
    status=1
  else
    verdict=$(read_verdict "$reply")
    echo "VERDICT=${verdict:-MISSING}"
  fi
  [ -z "$before" ] || echo "TREE=$before"

  head_after=$(git rev-parse -q --verify HEAD 2>/dev/null)
  if [ "$head_before" != "$head_after" ]; then
    echo "WARNING: HEAD moved while Codex ran, from ${head_before:-nothing} to ${head_after:-nothing}"
  fi
  if [ "$staged_before" != "$(staged)" ]; then
    echo "WARNING: what's staged changed while Codex ran. See: git diff --cached"
  fi
  if [ -z "$before" ]; then
    echo "NOTE: can't tell whether files changed while Codex ran (not a Git repository, or Git can't read a file)"
  elif ! after=$(snapshot); then
    echo "WARNING: couldn't check whether files changed while Codex ran"
  elif [ "$before" != "$after" ]; then
    echo "WARNING: files changed while Codex ran. See: git diff $before $after"
    git diff --no-ext-diff --no-color --stat "$before" "$after"
  fi
  return "$status"
}

command=${1:-}
[ $# -eq 0 ] || shift
if [ "$command" != run ]; then
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not inside a Git working tree"
fi
case "$command" in
  changes) list_changes ${1+"$@"} ;;
  diff) print_diff "$@" ;;
  run) run_round "$@" ;;
  *) die "unknown command '$command' (expected changes, diff or run)" ;;
esac
