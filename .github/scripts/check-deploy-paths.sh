#!/usr/bin/env bash
# CI guardrail: prove the deploy.yml push path filter selects what it should.
# deploy.yml auto-APPLIES to live mini04 on every merge touching what mini04.yml
# reads, so docs, *.example files and other hosts' roles must NOT trigger it,
# while mini04.yml, its roles, inventory and the encrypted vault.yml MUST. This evaluates the
# real `on.push.paths` list (read with yq) against a fixture table, using
# GitHub's order semantics: the LAST pattern that matches a path decides.
# GitHub-side proof of the same behaviour is recorded in the PR (probe branch).
#
# Env: DEPLOY_WORKFLOW (default .github/workflows/deploy.yml), used by tests
# to feed a mutated copy.
set -euo pipefail

wf="${DEPLOY_WORKFLOW:-.github/workflows/deploy.yml}"

# Glob -> anchored regex. Only the metacharacters GitHub documents that we
# use are supported; anything else fails closed instead of silently
# mis-evaluating.
glob_to_regex() {
  local g="$1" out="^" i c
  for ((i = 0; i < ${#g}; i++)); do
    c="${g:i:1}"
    case "$c" in
      '*')
        if [[ "${g:i+1:2}" == '*/' ]]; then
          # `**/` matches zero or more directories (ansible/**/*.md also
          # matches ansible/README.md).
          out+='(.*/)?'
          i=$((i + 2))
        elif [[ "${g:i+1:1}" == '*' ]]; then
          out+='.*'
          i=$((i + 1))
        else
          out+='[^/]*'
        fi
        ;;
      '?') out+='[^/]' ;;
      '.') out+='\.' ;;
      '/' | '-' | '_' | [A-Za-z0-9]) out+="$c" ;;
      *) out+="\\$c" ;;
    esac
  done
  printf '%s$' "$out"
}

patterns=()
while IFS= read -r line; do
  patterns+=("$line")
done < <(yq -r '.on.push.paths[]' "$wf")
if [[ ${#patterns[@]} -eq 0 ]]; then
  echo "FAIL no on.push.paths in $wf"
  exit 1
fi

for p in "${patterns[@]}"; do
  if [[ "$p" == *'['* || "$p" == *']'* || "$p" == *'{'* || "$p" == *'}'* || "$p" == *'+'* ]]; then
    echo "unsupported glob metacharacter in pattern: $p" >&2
    exit 2
  fi
done

# Prints "run" if the path is selected by the filter, else "skip".
selected() {
  local path="$1" result="skip" p neg re
  for p in "${patterns[@]}"; do
    neg=0
    if [[ "$p" == '!'* ]]; then
      neg=1
      p="${p:1}"
    fi
    re="$(glob_to_regex "$p")"
    if [[ "$path" =~ $re ]]; then
      if ((neg)); then result="skip"; else result="run"; fi
    fi
  done
  printf '%s' "$result"
}

fail=0
check() {
  local expected="$1" got
  shift
  # A push deploys when ANY changed file is selected.
  got="skip"
  for f in "$@"; do
    if [[ "$(selected "$f")" == "run" ]]; then got="run"; fi
  done
  if [[ "$got" == "$expected" ]]; then
    echo "PASS $* $expected"
  else
    echo "FAIL $* expected=$expected got=$got"
    fail=1
  fi
}

check skip ansible/README.md
check skip ansible/STORAGE.md
check skip ansible/group_vars/all/vault.yml.example
check skip ansible/vars/luks_recovery.vault.yml.example
check skip ansible/roles/kiosk/README.md
check skip ansible/roles/host_config/README.md
check skip ansible/roles/edge_proxy/README.md
check skip ansible/roles/lockdown/README.md
check skip ansible/tests/lockdown/run.sh
check skip ansible/victus.yml
# The VPS is deployed by hand from the owner's Mac (ansible/edge-vps.yml).
check skip ansible/edge-vps.yml
check skip ansible/roles/vps_relay/tasks/main.yml
check skip ansible/roles/vps_relay/templates/nginx.conf.j2
check skip ansible/roles/host_config_victus/tasks/main.yml
check skip ansible/roles/k3s_host_prep/tasks/main.yml
check skip .github/workflows/deploy.yml
check skip docs/rebuild-node.md
check run ansible/mini04.yml
check run ansible/roles/kiosk/tasks/main.yml
check run ansible/roles/edge_proxy/tasks/main.yml
check run ansible/roles/edge_proxy/templates/nginx.conf.j2
check run ansible/roles/host_config/tasks/main.yml
check run ansible/roles/lockdown/tasks/main.yml
check run ansible/roles/lockdown/templates/lockdown.nft.j2
check run ansible/roles/lockdown/files/sysctl.conf
check run ansible/inventory.yml
check run ansible/group_vars/all/vault.yml
check skip ansible/group_vars/svc_jellyfin.yml
check run ansible/README.md ansible/roles/kiosk/tasks/main.yml

# Every playbook in ansible/ is either deployed by a push (selected by the filter AND run
# by deploy.yml) or listed here as manual, so a forgotten one fails.
#   victus.yml:   workflow_dispatch only, a merge never changes victus.
#   edge-vps.yml: by hand from the owner's Mac, never from any workflow (the VPS must not
#                 trust the CI deploy key).
manual=(victus.yml edge-vps.yml)
never_in_ci=(edge-vps.yml)

# The shell of every run step in the given workflows, comment lines dropped.
run_steps() { yq -r '.jobs[].steps[]?.run // ""' "$@" | sed '/^[[:space:]]*#/d'; }
mentions() { grep -qE "(^|[[:space:]/])${1//./\\.}([[:space:]]|\$)" <<<"$2"; }

deploy_runs="$(run_steps "$wf")"
for f in ansible/*.yml ansible/*.yaml; do
  [[ -f "$f" ]] || continue
  # A playbook is a list of plays; inventory.yml and requirements.yml are maps.
  plays="$(yq -r 'select(tag == "!!seq") | map(select(has("hosts") or has("import_playbook") or has("ansible.builtin.import_playbook"))) | length' "$f")"
  [[ "${plays:-0}" != 0 ]] || continue
  name="$(basename "$f")"
  if [[ " ${manual[*]} " == *" $name "* ]]; then
    check skip "$f"
  elif [[ "$(selected "$f")" == "run" ]] && mentions "$name" "$deploy_runs"; then
    echo "PASS $f deployed on push"
  else
    echo "FAIL $f is not wired into $wf (path filter and a run step) and not listed as manual"
    fail=1
  fi
done

shopt -s nullglob
all_runs="$(run_steps .github/workflows/*.yml .github/workflows/*.yaml "$wf")"
for name in "${never_in_ci[@]}"; do
  if mentions "$name" "$all_runs"; then
    echo "FAIL a workflow runs $name, which is manual only"
    fail=1
  else
    echo "PASS $name is run by no workflow"
  fi
done

exit "$fail"
