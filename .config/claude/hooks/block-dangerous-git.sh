#!/bin/bash
# Blocks git commands the user's rules forbid for agents (working-with-sailesh.md):
# they rewrite or discard work another agent may have in the same checkout.
# Plain pushes and --force-with-lease stay allowed; agents push their own branches.
# Eased 2026-12-14: tagged stash push/apply, branch -D on fix/feat/cc branches, checkout -- and
# restore on one explicit path, and merge --ff-only / --abort.

INPUT=$(cat)
COMMAND=$(echo "$INPUT" | jq -r '.tool_input.command // empty')
[ -z "$COMMAND" ] && exit 0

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
if echo "$COMMAND" | grep -qE "$G +stash( +(push|pop|apply|drop|clear|save|-u|-k|--)| *($|[;&|]))"; then
  if echo "$COMMAND" | grep -qE "$G +stash +push( +[^ ;&|]+)* +-m +[^ ;&|]+" ||
     echo "$COMMAND" | grep -qE "$G +stash +apply +[^ ;&|]+"; then :
  else
    block "git stash (only 'stash push -m <tag>' and 'stash apply <entry>' are allowed)"
  fi
fi
echo "$COMMAND" | grep -qE "$G +reset +(.* )?--hard" && block "git reset --hard"
if echo "$COMMAND" | grep -qE "$G +checkout +(.* )?--( |$)"; then
  REST=$(echo "$COMMAND" | grep -oE "checkout +(.* )?-- +[^;&|]*" | head -1 | sed -E 's/^.*-- +//')
  single_path "$REST" || block "git checkout -- (only one explicit path is allowed)"
fi
echo "$COMMAND" | grep -qE "$G +checkout +(.* )?--(ours|theirs)" && block "git checkout --ours/--theirs"
echo "$COMMAND" | grep -qE "$G +checkout +\.( |$)" && block "git checkout ."
if echo "$COMMAND" | grep -qE "$G +restore( |$)"; then
  if ! echo "$COMMAND" | grep -qE "$G +restore +--staged( +[^-][^ ]*)+ *($|[;&|])"; then
    REST=$(echo "$COMMAND" | grep -oE "restore +[^;&|]*" | head -1 | sed -E 's/^restore +//')
    # `restore <one path>` and `restore --worktree <one path>` are fine; --source and the rest are not.
    REST=$(echo "$REST" | sed -E 's/^(--worktree|-W) +//')
    single_path "$REST" || block "git restore (only --staged, or one explicit path, is allowed)"
  fi
fi
echo "$COMMAND" | grep -qE "$G +clean +(.* )?-[a-zA-Z]*f" && block "git clean -f"
if echo "$COMMAND" | grep -qE "$G +branch +(.* )?-D( |$)"; then
  NAMES=$(echo "$COMMAND" | grep -oE "branch +(.* )?-D +[^;&|]*" | head -1 | sed -E 's/^.*-D +//' | tr ' ' '\n' | sed '/^$/d')
  { [ -n "$NAMES" ] && ! echo "$NAMES" | grep -qvE '^(fix|feat|cc)/[^ ]+$'; } || block "git branch -D (only fix/, feat/ and cc/ branches)"
fi
if echo "$COMMAND" | grep -qE "$G +merge( |$)"; then
  echo "$COMMAND" | grep -qE "$G +merge +(.* )?(--ff-only|--abort)( |$)" || block "git merge (rebase only; --ff-only and --abort are allowed)"
fi
echo "$COMMAND" | grep -qE "$G +push +(.* )?(-f|--force)( |$)" && block "git push --force (use --force-with-lease)"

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
if echo "$COMMAND" | grep -qE "$G +push( +[^ ;&|]+)* +([^ ;&|]*:)?(refs/heads/)?(dev|main|master)( |$|[;&|])"; then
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

if echo "$COMMAND" | grep -qE "$G +commit( |$)"; then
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

exit 0
