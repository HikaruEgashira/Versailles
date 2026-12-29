#!/bin/bash
# Exercise the actual observer. No access to a token, the network or a real timer.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
sed '1,/^        run: |$/d;s/^          //' .github/workflows/runner-fallback.yml > "$root/recover"
export root RUN=41 BRANCH=topic EVENT=pull_request WORKFLOW=123 GITHUB_REPOSITORY=owner/app
unset GH_TOKEN GITHUB_TOKEN
sleep() { echo "$1" >> "$root/delays"; }
timeout() { shift; "$@"; }
gh() {
  case "$*" in
    *'api --paginate -X GET '*)
      echo lookup >> "$root/activity"
      case $scenario in
        blind) return 1 ;;
        transient) [[ $(wc -l < "$root/activity") -gt 1 ]] || return 1 ;;
      esac
      echo '{"workflow_runs":[{"id":51,"status":"in_progress"}]}' ;;
    *'/runs/51/jobs?'*)
      echo '{"jobs":[{"labels":["offstage-macos-gui"],"status":"in_progress","runner_id":23}]}' ;;
    *' -X GET '*)
      if [[ $scenario == stale ]]; then echo 42:1; else echo "41:$ATTEMPT"; fi ;;
    *' -X POST '*)
      local path=${*: -1}
      echo "${path##*/}" >> "$root/changes"
      case "$scenario:${path##*/}" in
        refusedDuring:cancel|lost:cancel|atGateLost:cancel|outage:rerun) return 1 ;;
      esac ;;
    *'/attempts/'*'/jobs?'*)
      echo read >> "$root/reads"
      local reads
      reads=$(wc -l < "$root/reads")
      jq -nc --arg s "$scenario" --argjson n "$reads" --arg op "$(head -1 "$root/changes")" '
        {id:17, runner_id:0, status:"queued", steps:[], labels:["instabox-large"], created_at:"2020-01-01T00:00:00Z"}
        | if $op!="cancel" and ($s=="busy" or $s=="blind" or $s=="transient") then
            .labels=["offstage-macos-gui"]
            | if ($s=="busy" and $n==1) or ($s=="blind" and $n<=2) or ($s=="transient" and $n<=6)
              then .created_at=(now-660 | todateiso8601)
              elif $s!="blind" then .runner_id=9 | .status="in_progress" else . end
          elif $s=="limit" then .labels=["xcode-27"] | .status="completed" | .conclusion="cancelled"
          elif $s=="refused" or ($s=="refusedAtCheck" and $n>1) or ($s=="refusedDuring" and $op=="cancel")
            then .status="completed" | .conclusion="failure"
          elif $s=="manual" then .status="completed" | .conclusion="cancelled"
          elif $s=="started" or ($s=="arrived" and $n>1) then .status="in_progress" | .runner_id=7
          elif $op=="cancel" then .status="completed" | .conclusion="cancelled"
            | if $s=="atGate" or $s=="pastGate" or $s=="atGateLost" then .runner_id=7 |
                .steps=[{name:"Set up job",conclusion:"success"},
                  {name:"Wait for the queue decision",conclusion:(if $s=="pastGate" then "success" else "cancelled" end)}]
              else . end
          else . end
        | if $s=="partial" then {total_count:2,jobs:[.,(.runner_id=8)]} else {total_count:1,jobs:[.]} end' ;;
    *'--jq .status') echo completed ;;
    *'/check-runs/17/annotations'*) echo 'not acquired by Runner of type hosted' ;;
    *) echo "Unexpected call $*" >&2; return 1 ;;
  esac
}
export -f gh sleep timeout
bad=0
for scenario in expired refused refusedAtCheck refusedDuring arrived started manual stale partial busy transient blind lost outage atGate atGateLost pastGate limit; do
  export scenario ATTEMPT=1 ACTION=requested
  for f in reads activity delays changes; do : > "$root/$f"; done
  code=0; wanted=0; expected=''; msg=''
  case $scenario in
    expired|atGate) expected=cancel,rerun ;;
    refused|refusedAtCheck) expected=rerun ;;
    refusedDuring|lost) expected=cancel,rerun; msg='::warning::' ;;
    partial) msg='::warning::' ;;
    blind) expected=cancel,rerun; wanted=1; msg='::error::' ;;
    outage) expected=cancel,rerun,rerun,rerun; wanted=1; msg='::error::' ;;
    pastGate|atGateLost) expected=cancel; wanted=1; msg='::error::' ;;
    limit) ATTEMPT=5; ACTION=completed ;;
  esac
  command timeout 10 bash -eo pipefail "$root/recover" >"$root/out" 2>&1 || code=$?
  actual=$(paste -sd, "$root/changes")
  if [[ $code != "$wanted" || $actual != "$expected" ]] ||
     { [[ -n $msg ]] && ! grep -q "$msg" "$root/out"; } ||
     { [[ $scenario == busy ]] && [[ ! -s "$root/delays" ]]; }; then
    echo "FAIL $scenario expected [$expected] exit $wanted, observed [$actual] exit $code"
    cat "$root/out"
    bad=$((bad+1))
  else
    echo "PASS $scenario"
  fi
done
echo "$bad failed"
test "$bad" = 0
