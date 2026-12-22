#!/usr/bin/env bash
# Merge GitHub PRs onto main in a temporary clone and run every quality gate there.
# Usage: bash scripts/check-prs.sh [--with-local] [PR number ...]
#   no numbers     check main alone
#   --with-local   add the uncommitted changes to tracked files in this checkout
# Exits 0 only if every PR merges and every gate passes. Your checkout is not touched.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

if ! command -v firefox >/dev/null || ! command -v geckodriver >/dev/null; then
  command -v nix-shell >/dev/null || { echo "firefox and geckodriver must be on PATH" >&2; exit 2; }
  [ -z "${CHECK_PRS_NIX:-}" ] || { echo "nix-shell did not supply firefox and geckodriver" >&2; exit 2; }
  # nix-shell sets its own TMPDIR and deletes it on exit, which would take the logs with it.
  export CHECK_PRS_NIX=1 CHECK_PRS_TMP="${TMPDIR:-/tmp}"
  exec nix-shell -p firefox geckodriver --run "bash scripts/check-prs.sh $(printf '%q ' "$@")"
fi

with_local=
if [ "${1:-}" = --with-local ]; then with_local=1; shift; fi
for n in "$@"; do
  [[ $n =~ ^[0-9]+$ ]] || { echo "not a PR number: $n" >&2; exit 2; }
done

# HTTPS needs no key, so this also works where the SSH key is hidden.
url=$(git remote get-url origin | sed -E 's#^(ssh://)?git@github\.com[:/]#https://github.com/#')
work=$(mktemp -d "${CHECK_PRS_TMP:-${TMPDIR:-/tmp}}/check-prs.XXXXXX")
logs=$work/logs
mkdir "$logs"
# ~/.npm is read-only in the Claude Code sandbox.
export npm_config_cache="${XDG_CACHE_HOME:-$HOME/.cache}/claude-pointer-npm"
failed=0

git diff --binary HEAD >"$work/local.diff"
git clone -q "$url" "$work/base" || exit 2
cp -a "$work/base" "$work/tree"
cd "$work/tree" || exit 2
echo "main     $(git rev-parse HEAD)"
for n in "$@"; do
  git fetch -q origin "refs/pull/$n/head" || { echo "PR #$n: fetch failed"; failed=1; continue; }
  sha=$(git rev-parse FETCH_HEAD)
  if git -c user.name=check -c user.email=check@localhost merge -q --no-edit FETCH_HEAD >"$logs/merge-$n.log" 2>&1; then
    echo "PR #$n   $sha"
  else
    echo "PR #$n   $sha   CONFLICT, left out: $(git diff --name-only --diff-filter=U | tr '\n' ' ')"
    git merge --abort
    failed=1
  fi
done
if [ -n "$with_local" ] && [ -s "$work/local.diff" ]; then
  git update-index -q --refresh # the copy changed the file times
  git apply --3way "$work/local.diff" 2>"$logs/local.log" || { cat "$logs/local.log"; exit 1; }
  echo "local    $(git diff --cached --name-only | tr '\n' ' ')"
fi
tree=$(git write-tree)

install() { (cd "$work/$1" && npm ci >"$logs/ci-$1.log" 2>&1); }
install base & base_pid=$!
install tree || { echo "npm ci failed:"; grep 'npm error' "$logs/ci-tree.log"; exit 1; }
wait "$base_pid" || echo "npm ci failed on main itself, see $logs/ci-base.log"
warnings() { grep -E '^npm warn' "$logs/ci-$1.log" | sort -u; }
echo; echo "New npm install warnings:"
comm -13 <(warnings base) <(warnings tree) | sed 's/^/  /'
for t in base tree; do echo "Audit $t: $(grep -E 'vulnerabilit' "$logs/ci-$t.log" | head -1)"; done

# The e2e harness and the helper tests both rebuild helper/dist, so e2e gets its own copy.
cp -a "$work/tree" "$work/e2e"
gate() {
  local name=$1 dir=$2 start=$SECONDS
  shift 2
  if (cd "$work/$dir" && "$@") >"$logs/$name.log" 2>&1; then
    echo "PASS $name ($((SECONDS - start))s)"
  else
    echo "FAIL $name ($((SECONDS - start))s)  $logs/$name.log"
    return 1
  fi
}
echo
pids=()
gate deps tree npm ls --all & pids+=($!)
gate typecheck tree npm run typecheck & pids+=($!)
gate lint tree npm run lint & pids+=($!)
gate test-helper tree npm test -w helper & pids+=($!)
gate test-extension tree npm test -w extension & pids+=($!)
gate lint-ext tree npm run lint:ext & pids+=($!)
gate e2e e2e npm run test:e2e -w extension & pids+=($!)
for p in "${pids[@]}"; do wait "$p" || failed=1; done

echo; echo "Warnings in the gate logs:"
grep -iE 'warn|deprecat' "$logs"/{typecheck,lint,test-helper,test-extension,lint-ext}.log |
  grep -vE -- '--warnings-as-errors|warnings +0 *$|[(, ]0 warnings' | sed "s#^$logs/#  #"

# A repeat shows whether a browser failure is constant or random. It does not turn FAIL into PASS.
for f in $(grep -oE 'FAIL +tests/e2e/[^ ]+' "$logs/e2e.log" | awk '{print $2}' | sort -u | head -3); do
  ok=0
  for _ in 1 2 3 4 5; do
    (cd "$work/e2e/extension" && npx vitest run --config vitest.e2e.config.ts "$f") >>"$logs/e2e-repeat.log" 2>&1 && ok=$((ok + 1))
  done
  echo "Repeat of $f: $ok of 5 passed"
done

rm -rf "$work"/{base,tree,e2e}
echo
echo "Logs: $logs"
echo "Tested tree: $tree"
echo "After the merges, this must print the same hash:"
echo "  git fetch -q $url main && git rev-parse 'FETCH_HEAD^{tree}'"
exit "$failed"
