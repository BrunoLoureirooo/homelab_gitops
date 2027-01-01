#!/usr/bin/env bash
# CI guardrail for the Talos app set (plan 15-03): the hand-edited
# talos/apps/*.yaml Applications stay consistent with the empty-cluster ratchet.
#   1  talos/test/empty-cluster-expectations.txt has exactly one line per
#      Application in talos/apps/, and every Application has a line (a missing
#      or extra app fails the ratchet).
#   2  talos/apps/ holds only *.yaml files: Argo CD also reads .yml and .json, which
#      rule 1 and bootstrap-argocd.sh would not see.
#
# Prints `TALOS-APPS <rule> <file>: <reason>`; never file contents.
# Env: TALOS_REPO_ROOT (default: this repository), used by the self-test.
set -uo pipefail

root="${TALOS_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
cd "$root" || exit 2

bad=0
viol() {
  echo "TALOS-APPS $1 $2: $3"
  bad=1
}

if [[ ! -d talos/apps ]]; then
  echo "OK (no talos/apps)"
  exit 0
fi
command -v yq >/dev/null || {
  echo "check-talos-apps: yq is required" >&2
  exit 2
}

# --- rule 1: the empty-cluster ratchet has exactly one line per Application -----------------
exp=talos/test/empty-cluster-expectations.txt
if [[ -f "$exp" ]]; then
  want="$(find talos/apps -maxdepth 1 -name '*.yaml' | wc -l | tr -d ' ')"
  got="$(grep -v '^#' "$exp" | sed 's/#.*//' | awk 'NF >= 3' | wc -l | tr -d ' ')"
  if [[ "$want" != "$got" ]]; then
    viol 1 "$exp" "$got expectation lines for $want Applications in talos/apps"
  fi
  while IFS= read -r f; do
    app="$(yq -r '.metadata.name' "$f")"
    grep -v '^#' "$exp" | sed 's/#.*//' | awk -v a="$app" '$1 == a { found = 1 } END { exit found ? 0 : 1 }' ||
      viol 1 "$exp" "no expectation line for the Application $app"
  done < <(find talos/apps -maxdepth 1 -name '*.yaml' | sort)
fi

# --- rule 2: nothing but *.yaml files -----------------------------------------------------
while IFS= read -r f; do
  viol 2 "$f" "only *.yaml files belong in talos/apps"
done < <(find talos/apps -mindepth 1 -maxdepth 1 ! \( -type f -name '*.yaml' \) | sort)

if ((bad)); then
  exit 1
fi
echo "OK: talos apps guard"
