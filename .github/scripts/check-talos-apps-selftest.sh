#!/usr/bin/env bash
# Self-test of check-talos-apps.sh: the guard passes on the real tree and fails
# on an extra or deleted Application, a missing expectation line and a file Argo CD
# reads but the guard does not count, so it cannot be a rubber stamp. Works on a copy in a temp dir.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
guard="$here/check-talos-apps.sh"
[[ -d "$repo/talos/apps" ]] || {
  echo "OK (no talos/apps)"
  exit 0
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0

fresh() { # fresh: a clean copy of talos/ in $tmp/r
  rm -rf "$tmp/r"
  mkdir -p "$tmp/r"
  cp -R "$repo/talos" "$tmp/r/"
}
run_guard() { TALOS_REPO_ROOT="$tmp/r" bash "$guard" >"$tmp/out.txt" 2>&1; }
expect_fail() { # expect_fail <label>
  if run_guard; then
    echo "SELFTEST FAIL: $1: the guard passed but must fail"
    fail=1
  elif ! grep -q '^TALOS-APPS' "$tmp/out.txt"; then
    echo "SELFTEST FAIL: $1: the guard failed without a TALOS-APPS line"
    fail=1
  fi
}

fresh
if ! run_guard; then
  echo "SELFTEST FAIL: the guard fails on an untouched copy"
  cat "$tmp/out.txt"
  fail=1
fi

fresh
cp "$tmp/r/talos/apps/sealed-secrets-set.yaml" "$tmp/r/talos/apps/extra.yaml"
expect_fail "an extra file in talos/apps"

fresh
sed -i.bak '/^sealed-secrets-set /d' "$tmp/r/talos/test/empty-cluster-expectations.txt"
rm -f "$tmp/r/talos/test/empty-cluster-expectations.txt.bak"
expect_fail "a missing expectation line"

fresh
rm "$tmp/r/talos/apps/vaultwarden.yaml"
expect_fail "a deleted Application"

fresh
cp "$tmp/r/talos/apps/sealed-secrets-set.yaml" "$tmp/r/talos/apps/extra.yml"
expect_fail "a .yml file in talos/apps"

if ((fail)); then
  exit 1
fi
echo "OK: talos apps guard self-test"
