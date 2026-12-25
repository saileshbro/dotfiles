#!/bin/bash
# Tests for block-dangerous-git.sh. Each line of cases.tsv holds the wanted decision and a command.
# Run: bash .config/claude/hooks/tests/run.sh
HERE=$(cd "$(dirname "$0")" && pwd)
GUARD=${1:-$HERE/../block-dangerous-git.sh}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
printf 'A dash — here\n' > "$TMP/BODY"
printf 'Plain words.\n' > "$TMP/GOOD"
PASS=0
FAIL=0

decide() {
  local OUT CODE
  OUT=$(jq -n --arg c "$1" --arg d "${2:-$TMP}" '{tool_input: {command: $c}, cwd: $d}' | /bin/bash "$GUARD" 2>>"$TMP/said")
  CODE=$?
  printf '%s\n' "$OUT" >> "$TMP/said"
  if [ $CODE -eq 2 ]; then echo block
  elif [ -n "$OUT" ]; then echo "$OUT" | jq -r .hookSpecificOutput.permissionDecision
  else echo pass; fi
}

check() {
  if [ "$1" = "$2" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL want $1, got $2: $3"; fi
}

while IFS=$'\t' read -r WANT CMD; do
  [ -n "$WANT" ] && check "$WANT" "$(decide "$CMD")" "$CMD"
done < "$HERE/cases.tsv"

git init -q -b main "$TMP/repo"
git init -q -b main "$TMP/other"
while IFS=$'\t' read -r WANT B64; do
  CMD=$(printf '%s' "$B64" | base64 -d)
  check "$WANT" "$(printf '%s' "$CMD" | python3 -I "$HERE/../commit_after_new_branch.py" && echo pass || echo block)" "new branch: $CMD"
done < <(jq -r '.[] | [.want, (.command | @base64)] | @tsv' "$HERE/new_branch_cases.json")
check block "$(decide "git switch -c feat/x && cd $TMP/other && git commit -m x" "$TMP/repo")" "branch made in one repo, commit in another"
check block "$(decide "git switch -c feat/x && command cd $TMP/other && git commit -m x" "$TMP/repo")" "command cd to another repo"
check pass "$(decide "cd $TMP/repo && git switch -c feat/x && git commit -m x" "$TMP/other")" "cd before the branch is made"
while IFS=$'\t' read -r WANT CMD; do
  [ -n "$WANT" ] && check "$WANT" "$(decide "$CMD" "$TMP/repo")" "on main: $CMD"
done < "$HERE/cases-on-main.tsv"

check pass "$(decide $'git -C /nonexistent commit -F - <<\'EOF\'\nExplain why git add -A is blocked\nEOF')" "heredoc that mentions a command"
check block "$(decide $'gh pr create --title x --body-file - <<\'EOF\'\nOne — two\nEOF')" "heredoc body with a dash"
check block "$(decide $'cat <<\'EOF\' > a\nhi\nEOF\ngit add -A')" "command after a heredoc"

check block "$(decide $'g<<Xit add -A\nX')" "command word split by a heredoc"
check ask "$(decide $'git push -<<X-no-verify\nX')" "flag split by a heredoc"
printf '{"tool_input":{"command":"%s0067it reset --hard"}}' '\u' | bash "$GUARD" >/dev/null 2>&1
check 2 $? "command with an escaped letter"

git init -q -b main "$TMP/on-main"
check block "$(decide "git -C $TMP/on-main commit -m x")" "commit on main"

RULES=$(grep -oE '(^|[ ;&|])(block|refuse|ask) "[^"$]+' "$GUARD" | sed -E 's/^.*(block|refuse|ask) "//')
check yes "$([ "$(printf '%s\n' "$RULES" | wc -l)" -ge 15 ] && echo yes)" "the rules are found in the guard"
while IFS= read -r RULE; do
  check fired "$(grep -qF -- "$RULE" "$TMP/said" && echo fired)" "no case makes this rule fire: $RULE"
done <<< "$RULES"

echo "$PASS passed, $FAIL failed"
[ $FAIL -eq 0 ]
