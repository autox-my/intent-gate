#!/usr/bin/env bash
# Gate-config loosening guard (inspired by cookout ADR 0171).
# Refuses changes to gate/CI/trust files unless a non-merge commit touching each
# changed file in <base>..HEAD carries a human approval trailer:
#   Gate-approved-by: <human> (<reason or ref>)
set -euo pipefail

base="${GATE_GUARD_BASE:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --base)
      [ $# -ge 2 ] || { echo "gate-guard: --base requires a revision" >&2; exit 2; }
      base="$2"
      shift 2
      ;;
    --base=*)
      base="${1#--base=}"
      shift
      ;;
    -h|--help)
      echo "usage: gate-guard.sh [--base <rev>]"
      exit 0
      ;;
    *)
      echo "gate-guard: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

is_protected() {
  case "$1" in
    scripts/check.sh|\
    scripts/gate-guard.sh|\
    scripts/sign-baseline.sh|\
    baselines/trust.yml|\
    .github/workflows/*.yml|\
    .github/workflows/*.yaml)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

resolve_base() {
  if [ -n "$base" ] && [ "$base" != "0000000000000000000000000000000000000000" ]; then
    if ! git rev-parse --verify "${base}^{commit}" >/dev/null 2>&1; then
      echo "gate-guard: base commit not found in checkout: $base" >&2
      return 1
    fi
    git rev-parse --verify "${base}^{commit}"
    return 0
  fi

  if git rev-parse --verify origin/main^{commit} >/dev/null 2>&1; then
    git merge-base origin/main HEAD
    return 0
  fi
  if git rev-parse --verify main^{commit} >/dev/null 2>&1; then
    git merge-base main HEAD
    return 0
  fi

  echo "gate-guard: could not resolve base commit (pass --base <rev>)" >&2
  return 1
}

base_sha=$(resolve_base) || exit 1
violations=0

# 1. Uncommitted edits (staged, unstaged, or untracked) to protected files
# cannot carry a commit approval trailer and are always refused.
dirty_files=$(
  {
    git diff --name-only HEAD 2>/dev/null || true
    git diff --cached --name-only HEAD 2>/dev/null || true
    git ls-files --others --exclude-standard 2>/dev/null || true
  } | sort -u
)

while IFS= read -r file; do
  [ -z "$file" ] && continue
  if is_protected "$file"; then
    echo "gate-guard: uncommitted change to protected gate file: $file" >&2
    echo "  commit the change with trailer: Gate-approved-by: <human> (<reason>)" >&2
    violations=1
  fi
done <<< "$dirty_files"

# 2. Committed net diff in <base>..HEAD: every touched protected file must be
# covered by a non-merge commit touching that file with a Gate-approved-by trailer.
committed_files=$(git diff --name-only "${base_sha}..HEAD")

while IFS= read -r file; do
  [ -z "$file" ] && continue
  if is_protected "$file"; then
    msgs=$(git log --no-merges --format=%B "${base_sha}..HEAD" -- "$file")
    if ! printf '%s\n' "$msgs" | grep -Eq '^Gate-approved-by: [^[:space:]].*$'; then
      echo "gate-guard: protected gate file modified without approval trailer: $file" >&2
      echo "  add a commit touching $file with trailer: Gate-approved-by: <human> (<reason>)" >&2
      violations=1
    fi
  fi
done <<< "$committed_files"

if [ "$violations" -ne 0 ]; then
  exit 1
fi

echo "gate-guard: ok (base ${base_sha:0:7})"
