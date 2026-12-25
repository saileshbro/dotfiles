#!/bin/bash
# Tests for git-pr, against a local bare remote and a fake gh. Nothing leaves this machine.
# Run: bash .config/git/tests/run.sh
HERE=$(cd "$(dirname "$0")" && pwd)
GIT_PR=${1:-$HERE/../bin/git-pr}
ROOT=$(mktemp -d) || exit 1
ROOT=$(cd "$ROOT" && pwd -P) || exit 1
trap 'rm -rf "$ROOT"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export HOME=$ROOT/home GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=$ROOT/gitconfig TMPDIR=$ROOT/tmp
export GIT_TERMINAL_PROMPT=0 FAKE=$ROOT/fake PATH=$ROOT/bin:$PATH
mkdir -p "$HOME" "$TMPDIR" "$FAKE" "$ROOT/bin"
git config --file "$GIT_CONFIG_GLOBAL" user.name Test
git config --file "$GIT_CONFIG_GLOBAL" user.email test@example.com
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
# As in .config/git/config: git-pr has to be safe with both on.
git config --file "$GIT_CONFIG_GLOBAL" rebase.autoStash true
git config --file "$GIT_CONFIG_GLOBAL" rebase.updateRefs true

# gh pr view N prints fake/pr-N; gh pr list --head B prints fake/head-B (names use _ for /).
cat > "$ROOT/bin/gh" <<'EOF'
#!/bin/bash
case "$1 $2" in
  "pr view") cat "$FAKE/pr-$3" ;;
  "pr list") f="$FAKE/head-$(printf %s "$4" | tr / _)"; [ ! -f "$f" ] || cat "$f" ;;
  *) echo "fake gh: unexpected $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$ROOT/bin/gh"

PASS=0 FAIL=0
ok() { if eval "$2"; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s: %s\n%s\n' "$CASE" "$1" "$OUT"; fi; }
at() { git -C "$REPO" rev-parse "$1"; }
remote() { git --git-dir="$ORIGIN" rev-parse "$1"; }
run() { OUT=$(cd "${IN:-$REPO}" && bash "$GIT_PR" "$@" 2>&1); CODE=$?; }
commit() { # dir file text
  printf '%s\n' "$3" > "$1/$2" && git -C "$1" add "$2" && git -C "$1" commit -qm "$2: $3"
}
pr() { printf 'OPEN\t%s\t%s\tfalse\n' "$2" "$3" > "$FAKE/pr-$1"; }
# A repo on main with branches feat/a (PR 1) and feat/b (PR 2) pushed, and no local copy of either.
setup() {
  CASE=$1 IN= OUT=
  rm -rf "$ROOT/origin.git" "$ROOT/repo" "$ROOT/other" "$FAKE"/*
  ORIGIN=$ROOT/origin.git REPO=$ROOT/repo
  git init -q --bare "$ORIGIN"
  git init -q "$REPO"
  git -C "$REPO" remote add origin "$ORIGIN"
  commit "$REPO" shared one
  git -C "$REPO" push -q origin main
  for b in a b; do
    git -C "$REPO" switch -qc "feat/$b" main
    commit "$REPO" "$b" new
    git -C "$REPO" push -q origin "feat/$b"
  done
  git -C "$REPO" switch -q main
  git -C "$REPO" branch -qD feat/a feat/b
  git -C "$REPO" fetch -q origin
  git -C "$REPO" remote set-head origin main
  pr 1 feat/a main; pr 2 feat/b main
}
move_main() { # a commit lands on origin/main from somewhere else
  git clone -q "$ORIGIN" "$ROOT/other" && commit "$ROOT/other" "$1" "$2" && git -C "$ROOT/other" push -q origin main
}

setup "clean merge"
run merge 1
ok "exit 0" '[ $CODE = 0 ]'
ok "remote main has the PR" '[ "$(remote main)" = "$(remote feat/a)" ]'
ok "local main moved" '[ "$(at main)" = "$(remote main)" ]'
ok "still on main" '[ "$(git -C "$REPO" branch --show-current)" = main ]'
ok "no worktree left" '[ "$(git -C "$REPO" worktree list | wc -l)" -eq 1 ] && [ -z "$(ls "$TMPDIR")" ]'

setup "rebases when main moved, without moving the checkout"
move_main c new
git -C "$REPO" switch -qc wip; echo edit >> "$REPO/shared"
run merge 1
ok "exit 0" '[ $CODE = 0 ]'
ok "linear history" '[ "$(remote feat/a^)" = "$(git -C "$ROOT/other" rev-parse main)" ]'
ok "still on wip" '[ "$(git -C "$REPO" branch --show-current)" = wip ]'
ok "edit kept" '[ "$(tail -1 "$REPO/shared")" = edit ]'

setup "dirty main in the way: both PRs land, exit 0"
echo mine > "$REPO/a"; BEFORE=$(at main)
run merge 1 2
ok "exit 0" '[ $CODE = 0 ]'
ok "both landed" 'git --git-dir="$ORIGIN" cat-file -e main:a && git --git-dir="$ORIGIN" cat-file -e main:b'
ok "warned" 'case $OUT in *"warning: local main is behind"*) true ;; *) false ;; esac'
ok "local edit kept" '[ "$(cat "$REPO/a")" = mine ] && [ "$(at main)" = "$BEFORE" ]'

setup "local main has its own commits"
git -C "$REPO" switch -q --detach; git -C "$REPO" switch -q main; commit "$REPO" own work; OWN=$(at main)
git -C "$REPO" switch -qc elsewhere
run merge 1
ok "exit 0" '[ $CODE = 0 ]'
ok "own commit still on main" '[ "$(at main)" = "$OWN" ]'
ok "warned" 'case $OUT in *"has commits that origin/main does not"*) true ;; *) false ;; esac'

setup "unpushed commit on the PR branch"
git -C "$REPO" switch -q feat/a; commit "$REPO" secret new; git -C "$REPO" switch -q main; BEFORE=$(remote main)
run merge 1
ok "refused" '[ $CODE = 1 ]'
ok "nothing pushed" '[ "$(remote main)" = "$BEFORE" ] && ! git --git-dir="$ORIGIN" cat-file -e feat/a:secret 2>/dev/null'
run sync 1
ok "sync publishes it" '[ $CODE = 0 ] && git --git-dir="$ORIGIN" cat-file -e feat/a:secret'

setup "PR based on another PR"
pr 2 feat/b feat/a; printf '1\tOPEN\tx\n' > "$FAKE/head-feat_a"; BEFORE=$(remote feat/a)
run merge 2
ok "refused" '[ $CODE = 1 ]'
ok "names the parent" 'case $OUT in *"PR #1"*) true ;; *) false ;; esac'
ok "parent untouched" '[ "$(remote feat/a)" = "$BEFORE" ]'
run merge 2 --into-parent
ok "allowed with the flag" '[ $CODE = 0 ] && git --git-dir="$ORIGIN" cat-file -e feat/a:b'

setup "PR based on a merged PR"
pr 2 feat/b feat/a; printf '1\tMERGED\t%s\n' "$(remote feat/a)" > "$FAKE/head-feat_a"
run merge 2
ok "refused while the branch is where the PR left it" '[ $CODE = 1 ]'
printf '1\tMERGED\tolder\n' > "$FAKE/head-feat_a"
run merge 2
ok "allowed once the branch moved on" '[ $CODE = 0 ]'

setup "long-lived base named in git config"
pr 2 feat/b feat/a; printf '1\tOPEN\tx\n' > "$FAKE/head-feat_a"; git -C "$REPO" config --add pr.trunk feat/a
run merge 2
ok "allowed" '[ $CODE = 0 ]'

setup "dirty PR worktree"
git -C "$REPO" worktree add -q "$ROOT/wtp" feat/a; echo edit > "$ROOT/wtp/shared"
move_main shared other; BEFORE=$(remote main)
run merge 1
ok "refused" '[ $CODE = 1 ] && [ "$(remote main)" = "$BEFORE" ]'
ok "edit kept, no conflict, no stash" '[ "$(cat "$ROOT/wtp/shared")" = edit ] && [ -z "$(git -C "$REPO" stash list)" ]'
git -C "$REPO" worktree remove --force "$ROOT/wtp"

setup "other local branches stay put"
git -C "$REPO" fetch -q origin feat/a:keep; KEEP=$(at keep); move_main c new
run merge 1
ok "exit 0" '[ $CODE = 0 ]'
ok "backup branch did not move" '[ "$(at keep)" = "$KEEP" ]'

setup "PR worktree folder is gone"
git -C "$REPO" worktree add -q "$ROOT/gone" feat/a; rm -rf "$ROOT/gone"
run merge 1
ok "says to prune" '[ $CODE = 1 ] && case $OUT in *"worktree prune"*) true ;; *) false ;; esac'

setup "tags named like the branches"
git -C "$REPO" tag feat/a main; commit "$REPO" t t; git -C "$REPO" tag main; git -C "$REPO" update-ref refs/heads/main refs/remotes/origin/main; git -C "$REPO" switch -qc aside
run merge 1
ok "lands" '[ $CODE = 0 ] && [ "$(remote refs/heads/main)" = "$(remote refs/heads/feat/a)" ]'
ok "no false warning" 'case $OUT in *"has commits that"*) false ;; *) true ;; esac'
ok "local main moved" '[ "$(at refs/heads/main)" = "$(remote refs/heads/main)" ]'

setup "conflict stops before any push"
move_main a other; BEFORE=$(remote main); PRTIP=$(remote feat/a)
run merge 1 2
ok "exit 1" '[ $CODE = 1 ]'
ok "nothing pushed" '[ "$(remote main)" = "$BEFORE" ] && [ "$(remote feat/a)" = "$PRTIP" ]'
ok "PR 2 not run" '! git --git-dir="$ORIGIN" cat-file -e main:b 2>/dev/null'
ok "says where to resolve" 'case $OUT in *"resolve in: $TMPDIR"*) true ;; *) false ;; esac'
WT=$(printf '%s\n' "$OUT" | sed -n 's/^  resolve in: //p')
echo both > "$WT/a"; git -C "$WT" add a; GIT_EDITOR=true git -C "$WT" rebase --continue >/dev/null 2>&1
git -C "$REPO" push -q --force-with-lease origin feat/a
run merge 1
ok "lands after the steps it printed" '[ $CODE = 0 ] && [ "$(git --git-dir="$ORIGIN" show main:a)" = both ]'

setup "main refuses the push"
printf '#!/bin/sh\n[ "$1" != refs/heads/main ]\n' > "$ORIGIN/hooks/update"; chmod +x "$ORIGIN/hooks/update"
run merge 1
ok "a merge that did not land fails" '[ $CODE != 0 ]'
ok "does not claim a merge" 'case $OUT in *"merged #1"*) false ;; *) true ;; esac'

setup "PR branch checked out in the caller"
git -C "$REPO" switch -q feat/a
run merge 1
ok "exit 0" '[ $CODE = 0 ]'
ok "landed" '[ "$(remote main)" = "$(remote feat/a)" ] && [ "$(at main)" = "$(remote main)" ]'

setup "dry run"
BEFORE=$(remote main)
run merge 1 --dry
ok "changes nothing" '[ $CODE = 0 ] && [ "$(remote main)" = "$BEFORE" ] && ! git -C "$REPO" show-ref -q --verify refs/heads/feat/a'

echo "$PASS passed, $FAIL failed"
[ $FAIL -eq 0 ]
