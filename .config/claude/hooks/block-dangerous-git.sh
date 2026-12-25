#!/bin/bash
# Blocks git commands the user's rules forbid for agents (working-with-sailesh.md):
# they rewrite or discard work another agent may have in the same checkout.
# Plain pushes and --force-with-lease stay allowed; agents push their own branches.
# Tests: bash .config/claude/hooks/tests/run.sh
# Eased 2026-12-14: tagged stash push/apply, branch -D on fix/feat/cc branches, checkout -- and
# restore on one explicit path, and merge --ff-only / --abort.

# This runs before every Bash call, and each rule below starts several processes. No rule can match
# without one of these words, so most commands leave here after one. The last two patterns cover words
# that only appear once the CODE step removes a heredoc or a >&1 from the middle of them.
may_match() {
  case "$1" in
    *"git "* | *"gh "* | *xcodebuild* | *[[:alpha:]-]"<<"* | *">&"[0-9][[:alpha:]]*) return 0 ;;
  esac
  return 1
}

INPUT=$(cat)
# JSON can spell a letter as a unicode escape, so text holding one is decoded before it is judged.
case "$INPUT" in *'\u'*) ;; *) may_match "$INPUT" || exit 0 ;; esac
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')
[ -z "$COMMAND" ] && exit 0
may_match "$COMMAND" || exit 0

# A rule is only worth its processes when the command holds the word the rule looks for.
says() { [[ "$COMMAND" == *"$1"* ]]; }

G='git( +-C +[^ ]+| +-c +[^ ]+)*'

block() {
  echo "BLOCKED: '$COMMAND' matches '$1'. The user's rules forbid this command for agents. Use a WIP commit, git show :2:<path>, or ask the user." >&2
  exit 2
}

# One explicit path: not empty, not a flag, not `.`, `./` or a glob, and only one word.
single_path() {
  local R="$1"
  R="${R#"${R%%[![:space:]]*}"}"; R="${R%"${R##*[![:space:]]}"}"
  [ -n "$R" ] && [[ "$R" != *" "* ]] && [[ "$R" != -* ]] && [[ "$R" != "." ]] && [[ "$R" != "./" ]] && [[ "$R" != *"*"* ]]
}

# Stash: a tagged push and an apply of a named entry are allowed. Bare stash, pop, drop, clear, save stay blocked.
if says stash && echo "$COMMAND" | grep -qE "$G +stash( +(push|pop|apply|drop|clear|save|-u|-k|--)| *($|[;&|]))"; then
  if echo "$COMMAND" | grep -qE "$G +stash +push( +[^ ;&|]+)* +-m +[^ ;&|]+" ||
     echo "$COMMAND" | grep -qE "$G +stash +apply +[^ ;&|]+"; then :
  else
    block "git stash (only 'stash push -m <tag>' and 'stash apply <entry>' are allowed)"
  fi
fi
says reset && echo "$COMMAND" | grep -qE "$G +reset +(.* )?--hard" && block "git reset --hard"
if says checkout && echo "$COMMAND" | grep -qE "$G +checkout +(.* )?--( |$)"; then
  REST=$(echo "$COMMAND" | grep -oE "checkout +(.* )?-- +[^;&|]*" | head -1 | sed -E 's/^.*-- +//')
  single_path "$REST" || block "git checkout -- (only one explicit path is allowed)"
fi
says checkout && echo "$COMMAND" | grep -qE "$G +checkout +(.* )?--(ours|theirs)" && block "git checkout --ours/--theirs"
says checkout && echo "$COMMAND" | grep -qE "$G +checkout +\.( |$)" && block "git checkout ."
if says restore && echo "$COMMAND" | grep -qE "$G +restore( |$)"; then
  if ! echo "$COMMAND" | grep -qE "$G +restore +--staged( +[^-][^ ]*)+ *($|[;&|])"; then
    REST=$(echo "$COMMAND" | grep -oE "restore +[^;&|]*" | head -1 | sed -E 's/^restore +//')
    # `restore <one path>` and `restore --worktree <one path>` are fine; --source and the rest are not.
    REST=$(echo "$REST" | sed -E 's/^(--worktree|-W) +//')
    single_path "$REST" || block "git restore (only --staged, or one explicit path, is allowed)"
  fi
fi
says clean && echo "$COMMAND" | grep -qE "$G +clean +(.* )?-[a-zA-Z]*f" && block "git clean -f"
if says branch && echo "$COMMAND" | grep -qE "$G +branch +(.* )?-D( |$)"; then
  NAMES=$(echo "$COMMAND" | grep -oE "branch +(.* )?-D +[^;&|]*" | head -1 | sed -E 's/^.*-D +//' | tr ' ' '\n' | sed '/^$/d')
  { [ -n "$NAMES" ] && ! echo "$NAMES" | grep -qvE '^(fix|feat|cc)/[^ ]+$'; } || block "git branch -D (only fix/, feat/ and cc/ branches)"
fi
if says merge && echo "$COMMAND" | grep -qE "$G +merge( |$)"; then
  echo "$COMMAND" | grep -qE "$G +merge +(.* )?(--ff-only|--abort)( |$)" || block "git merge (rebase only; --ff-only and --abort are allowed)"
fi
says push && echo "$COMMAND" | grep -qE "$G +push +(.* )?(-f|--force)( |$)" && block "git push --force (use --force-with-lease)"

# The repo a git subcommand runs in: `git -C <dir>`, else the last `cd <dir>` before it, else the session cwd.
repo_dir() {
  local BEFORE DIR
  BEFORE=$(echo "$COMMAND" | sed -E "s/(git( +-C +[^ ]+| +-c +[^ ]+)* +$1).*/\\1/")
  DIR=$(echo "$BEFORE" | grep -oE "git +-C +[^ ]+ +$1" | tail -1 | awk '{print $3}')
  [ -z "$DIR" ] && DIR=$(echo "$BEFORE" | grep -oE '(^|[;&|] *)cd +[^ ;&|]+' | tail -1 | sed -E 's/.*cd +//')
  [ -z "$DIR" ] && DIR=$(echo "$INPUT" | jq -r '.cwd // empty')
  DIR="${DIR/#\~/$HOME}"; DIR="${DIR%\'}"; DIR="${DIR#\'}"
  echo "${DIR:-.}"
}

# Exception (user-approved 2026-11-23): in LeoCutsHQ, data and notes files that change daily may be
# committed on main and pushed straight to it. Code, AGENTS.md and docs/ still go through a PR.
LEOCUTS="$HOME/Projects/LeoCutsHQ"
DATA_FILES='^(scoreboard\.csv|learning\.md|log\.md|layouts\.json|handles\.json|payouts\.csv|idea-bank\.md|watchlist\.md|campaigns[^/]*\.md|takedowns\.md|facts\.md|research/.+)$'
is_leocuts() { [ "$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" = "$LEOCUTS" ]; }
only_data() { local f; f=$(cat); [ -n "$f" ] && ! echo "$f" | grep -qvE "$DATA_FILES"; }
# Paths named by `git add` inside this same command line: in a chained `git add X && git commit && git push`
# nothing is staged yet when the hook runs, so judge the paths that are about to be staged too.
added_paths() {
  echo "$COMMAND" | grep -oE "$G +add +[^;&|]*" | sed -E "s/^git( +-C +[^ ]+| +-c +[^ ]+)* +add +//" |
    tr ' ' '\n' | grep -vE '^-' | sed "s/['\"]//g" | sed '/^$/d'
}

# Default branches take work through a PR: never pushed to straight, never committed on.
if says push && echo "$COMMAND" | grep -qE "$G +push( +[^ ;&|]+)* +([^ ;&|]*:)?(refs/heads/)?(dev|main|master)( |$|[;&|])"; then
  PDIR=$(repo_dir push)
  if is_leocuts "$PDIR" && echo "$COMMAND" | grep -qE "$G +push( +-[a-zA-Z-]+)*( +origin)? +main( +[0-9]*>&?[^ ;&|]*)* *($|[;&|])" &&
     [ "$(git -C "$PDIR" symbolic-ref --short -q HEAD 2>/dev/null)" = "main" ] &&
     git -C "$PDIR" rev-parse -q --verify origin/main >/dev/null &&
     { git -C "$PDIR" log --format= --name-only origin/main..main; git -C "$PDIR" diff --cached --name-only; added_paths; } | sed '/^$/d' | sort -u | only_data; then
    :
  else
    block "git push to dev/main (push your fix/ or feat/ branch and open a PR)"
  fi
fi

if says commit && echo "$COMMAND" | grep -qE "$G +commit( |$)"; then
  DIR=$(repo_dir commit)
  BRANCH=$(git -C "$DIR" symbolic-ref --short -q HEAD 2>/dev/null)
  case "$BRANCH" in
    dev | main | master)
      if is_leocuts "$DIR" && [ "$BRANCH" = "main" ] &&
         ! echo "$COMMAND" | grep -qE "$G +commit.* (-a|--all|-i|--include|-o|--only|-[a-zA-Z]*a[a-zA-Z]*)( |$)" &&
         { git -C "$DIR" diff --cached --name-only; added_paths; } | sed '/^$/d' | sort -u | only_data; then
        :
      else
        block "git commit on $BRANCH (branch to fix/<slug> or feat/<slug> first)"
      fi ;;
  esac
fi

# Rules added 2026-12-22, moved here from prose in the rules folder. CODE is the command with heredoc
# bodies, quoted text and comments removed, so these rules never fire on text that is only mentioned.
# A command handed to a shell in quotes (bash -c "...") keeps its quoted text.
# Every rule from here on needs one of these words, or one put together by the CODE step (see may_match).
case "$COMMAND" in
  *add* | *commit* | *merge* | *land* | *"gh "* | *--no-verify* | *xcodebuild* | *[[:alpha:]-]"<<"* | *">&"[0-9][[:alpha:]]*) ;;
  *) exit 0 ;;
esac
CODE=$(printf '%s\n' "$COMMAND" | perl -0pe '
  s/<<-?\s*(["\x27]?)(\w+)\1([^\n]*)\n(?:.*?\n)?\s*\2(?=\n|\z)/$3/sg;
  unless (/\b(?:ba|z|da)?sh\s+-\w*c\b/) { s/\x27[^\x27]*\x27/Q/g; s/"(?:\\.|[^"\\])*"/Q/sg; }
  s/(^|\s)#[^\n]*/$1/g')
AT="(^|[;&|(\"']|&&)[[:space:]]*"
END="( |\$|[;&|)\"'])"

refuse() { echo "BLOCKED: $1" >&2; exit 2; }
has() { printf '%s\n' "$CODE" | grep -qE -- "$1"; }

if has "$AT$G +add( +[^ ;&|]+)* +(\.|\./)$END" ||
   { has "$AT$G +add( +[^ ;&|]+)* +(-A|--all)$END" && ! has "$AT$G +add +(-A|--all) +-- +[^ .]"; }; then
  refuse "stage explicit paths: git add path/a path/b, then check git status --short. Another agent may be mid-edit here."
fi
has "$AT$G +commit( +[^ ;&|]+)* +(-a|-am|--all)$END" &&
  refuse "git commit -a stages files you did not name. Run git add with explicit paths, then git commit."
printf '%s\n' "$CODE" | sed -E 's/[0-9]*>&[0-9]//g' |
  grep -qE '(^|[;&|(])[[:space:]]*([A-Za-z_]+=[^ ]+ +)*(xcslot [^|;&]*)?xcodebuild [^|;&]*(build|test|archive)[^|;&]*(\|[^|;&]+)*\| *(tail|head)( |$)' &&
  refuse "a build piped into tail or head hides its exit code. Send it to .logs/<name>.log, check the exit code, then read the log."

# Text other people read: commits, PRs, issues, releases. Checks the command and any body file it names.
if has "$AT$G +commit$END" || has "${AT}gh +(pr|issue|release) +(create|edit|comment|review)$END"; then
  # From the first such command onward, so a file edited earlier in the same call is not judged.
  PROSE=$(printf '%s' "$COMMAND" | perl -0ne 'print $1 if /(?:^|[;&|(\n])\s*((?:git\b[^\n;&|]*\scommit\b|gh\s+(?:pr|issue|release)\s+(?:create|edit|comment|review)\b).*)/s')
  for FILE in $(printf '%s\n' "$COMMAND" | grep -oE -- '(--body-file|--notes-file|-F|--file)[ =]+[^ ;&|]+' | sed -E "s/^[^ =]+[ =]+//; s/[\"']//g"); do
    case "$FILE" in /*) ;; *) FILE="$(echo "$INPUT" | jq -r '.cwd // "."')/$FILE" ;; esac
    [ -f "$FILE" ] && PROSE="$PROSE
$(cat "$FILE")"
  done
  printf '%s' "$PROSE" | grep -qiE 'co-authored-by: *(claude|codex)|generated (with|by) .{0,20}(claude|codex)|noreply@anthropic\.com' &&
    refuse "this text says an AI wrote it. Remove that line."
  printf '%s' "$PROSE" | perl -0ne 'exit(/\xe2\x80[\x93\x94]/ ? 0 : 1)' &&
    refuse "this text has an em or en dash. Use a comma, a colon or a new sentence."
fi

ask() {
  jq -n --arg r "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "ask", permissionDecisionReason: $r}}'
  exit 0
}

# These two are the owner's call, so they ask instead of refusing.
if has "${AT}gh( +-[^ ]+ +[^ ]+)* +pr +merge$END" ||
   { has "$AT$G +(pr +merge|stack +(merge|land))$END" && ! has "$G +(pr|stack) +[a-z]+[^;&|]* --dry"; }; then
  ask "This merges into a shared branch. Allow it only if you told the agent to merge."
fi
has "$AT$G +(commit|push)( +[^ ;&|]+)* +--no-verify$END" &&
  ask "--no-verify skips the repo's hooks. Allow it only if you told the agent to skip them."

exit 0
