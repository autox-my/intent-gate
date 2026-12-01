#!/usr/bin/env bash
# Hermetic tests for scripts/gate-guard.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
GUARD="$SCRIPT_DIR/gate-guard.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

init_repo() {
  local dir="$1"
  mkdir -p "$dir/scripts" "$dir/.github/workflows" "$dir/baselines"
  git -C "$dir" init -q -b main
  git -C "$dir" config user.name "Test"
  git -C "$dir" config user.email "test@example.com"
  printf '#!/usr/bin/env bash\necho ok\n' > "$dir/scripts/check.sh"
  printf 'name: check\n' > "$dir/.github/workflows/check.yml"
  printf 'keys: []\n' > "$dir/baselines/trust.yml"
  printf 'hello\n' > "$dir/README.md"
  git -C "$dir" add .
  git -C "$dir" commit -q -m "chore: initial"
  git -C "$dir" checkout -q -b feature/test
}

# 1. Unprotected file change -> PASS
r1="$tmp/r1"
init_repo "$r1"
echo "updated" >> "$r1/README.md"
git -C "$r1" add README.md
git -C "$r1" commit -q -m "docs: update readme"
(cd "$r1" && "$GUARD" --base main >/dev/null) || fail "unprotected file change should pass"

# 2. Protected file modified without trailer -> FAIL
r2="$tmp/r2"
init_repo "$r2"
echo "# weakened" >> "$r2/scripts/check.sh"
git -C "$r2" add scripts/check.sh
git -C "$r2" commit -q -m "chore: tweak check.sh"
if (cd "$r2" && "$GUARD" --base main >/dev/null 2>&1); then
  fail "unapproved check.sh edit should fail"
fi

# 3. Protected file modified with Gate-approved-by trailer -> PASS
r3="$tmp/r3"
init_repo "$r3"
echo "# approved" >> "$r3/scripts/check.sh"
git -C "$r3" add scripts/check.sh
git -C "$r3" commit -q -m "chore: update check.sh" -m "Gate-approved-by: fdx (test)"
(cd "$r3" && "$GUARD" --base main >/dev/null) || fail "approved check.sh edit should pass"

# 4. Trailer on unrelated commit does NOT approve protected file -> FAIL
r4="$tmp/r4"
init_repo "$r4"
echo "# ci change" >> "$r4/.github/workflows/check.yml"
git -C "$r4" add .github/workflows/check.yml
git -C "$r4" commit -q -m "ci: modify workflow"
echo "readme" >> "$r4/README.md"
git -C "$r4" add README.md
git -C "$r4" commit -q -m "docs: touch readme" -m "Gate-approved-by: fdx (unrelated)"
if (cd "$r4" && "$GUARD" --base main >/dev/null 2>&1); then
  fail "trailer on unrelated commit must not approve check.yml"
fi

# 5. Protected file changed then reverted (empty net diff) -> PASS
r5="$tmp/r5"
init_repo "$r5"
echo "# temp" >> "$r5/scripts/check.sh"
git -C "$r5" add scripts/check.sh
git -C "$r5" commit -q -m "chore: temp edit"
git -C "$r5" checkout main -- scripts/check.sh
git -C "$r5" commit -q -m "chore: revert temp edit"
(cd "$r5" && "$GUARD" --base main >/dev/null) || fail "reverted protected edit should pass"

# 6. Uncommitted edit to protected file -> FAIL
r6="$tmp/r6"
init_repo "$r6"
echo "# dirty" >> "$r6/baselines/trust.yml"
if (cd "$r6" && "$GUARD" --base main >/dev/null 2>&1); then
  fail "uncommitted edit to trust.yml should fail"
fi

# 7. Missing/invalid base commit -> FAIL (fail-safe)
if (cd "$r1" && "$GUARD" --base deadbeefdeadbeef >/dev/null 2>&1); then
  fail "missing base commit must fail safe"
fi

echo "PASS gate-guard_test (7/7 cases)"
