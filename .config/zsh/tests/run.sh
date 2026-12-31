#!/bin/bash
# Tests for gwrm --stale, on a local clone and a fake gh. Nothing leaves this machine.
# Run: bash .config/zsh/tests/run.sh
command -v zsh >/dev/null || { echo "zsh is not installed, gwrm not tested"; exit 0; }
FUNCTIONS=${1:-$(cd "$(dirname "$0")/.." && pwd)/.functions}
T=$(cd "$(mktemp -d)" && pwd -P) && [ -n "$T" ] || exit 1
trap 'rm -rf "$T"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null PATH=$T/bin:$PATH
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

git init -q -b trunk "$T/seed" && git -C "$T/seed" commit -q --allow-empty -m start
git clone -q "$T/seed" "$T/repo" && cd "$T/repo" || exit 1
git worktree add -q -b merged "$T/merged"
for b in unpushed squashed open offline odd dirty; do
  git worktree add -q -b "$b" "$T/$b" && git -C "$T/$b" commit -q --allow-empty -m "$b"
done
echo x > "$T/dirty/file"

# What `gh api .../commits/<sha>/pulls --jq` prints in each case.
mkdir "$T/bin" && cat > "$T/bin/gh" <<EOF2
#!/bin/bash
case "\$2" in
  */$(git rev-parse unpushed)/pulls) echo '{"message":"No commit found for SHA","status":"422"}'; exit 1 ;;
  */$(git rev-parse squashed)/pulls) echo 42 ;;
  */$(git rev-parse offline)/pulls) echo "error connecting to api.github.com" >&2; exit 1 ;;
  */$(git rev-parse odd)/pulls) echo '{"message":"odd answer"}' ;;
esac
EOF2
chmod +x "$T/bin/gh"

OUT=$(zsh -f -c 'source "$1"; gwrm --stale' zsh "$FUNCTIONS" 2>&1)
PASS=0 FAIL=0
want() { # kept|removed branch
  local got=removed; [ -d "$T/$2" ] && got=kept
  if [ "$got" = "$1" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL %s: want %s, got %s\n' "$2" "$1" "$got"; fi
}
for b in unpushed open offline odd dirty; do want kept "$b"; done
for b in squashed merged; do want removed "$b"; done
[ "$FAIL" = 0 ] || printf '%s\n' "$OUT"
echo "gwrm: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
