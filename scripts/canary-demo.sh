#!/usr/bin/env bash
# Canary demo: three releases of prod's podinfo go through the Argo Rollouts canary (20 percent, analysis, 50 percent,
# analysis, 100 percent) while a client loads the page over and over, as users would:
#   1. a good release (a new page message): the analysis passes twice and it is promoted, with no one approving it;
#   2. a bad release (the page pointed at a folder the image does not have): its pod passes its probes and is Ready,
#      but the page answers 500. The analysis fails, Argo Rollouts aborts the release on its own, and release 1 keeps
#      every pod;
#   3. prod synced back to what Git declares (make sync-prod), which is one more canary release.
# Releases 1 and 2 change the live Rollout directly, which is what Argo CD does when it syncs a merged commit to prod:
# the demo then needs no commit. prod shows OutOfSync until step 3. The way to undo a bad release that came from Git
# is a git revert (docs/runbook.md). Prints as it runs and records the run in docs/canary-demo.md.
source "$(dirname "$0")/lib.sh"

ns=prod rollout=podinfo out=docs/canary-demo.md traffic=examples/canary-demo/traffic.yaml client=canary-demo-traffic
# The rollout's steps, by index, as workloads/podinfo/overlays/prod/rollout.yaml declares them.
step_names=("set weight 20%" "analysis at 20%" "set weight 50%" "analysis at 50%" "promoted (100%)")
timeout=300

ro() { kubectl -n "$ns" get rollout "$rollout" -o jsonpath="$1"; }

cluster_exists || die "no kind cluster named '$CLUSTER' (run make up)"
[[ "$(app_state podinfo-prod)" == "Synced/Healthy" ]] \
  || die "podinfo-prod is '$(app_state podinfo-prod)', expected Synced/Healthy (run make sync-prod)"
[[ "$(ro '{.status.phase}')" == "Healthy" ]] || die "the podinfo Rollout is '$(ro '{.status.phase}')', expected Healthy"
replicas=$(ro '{.spec.replicas}')

md=$(mktemp)
trap 'rm -f "$md"; kubectl delete -f "$traffic" --ignore-not-found --wait=false >/dev/null 2>&1 || true' EXIT
heading() { log "$1"; printf '\n## %s\n\n' "$1" >> "$md"; }
note() { printf '%s\n\n' "$*" >> "$md"; }
# shown <command line>: runs it, prints it with its output, and records both.
shown() {
  local output
  output=$(bash -o pipefail -c "$1" 2>&1) || die "failed: $1"$'\n'"$output"
  printf '    $ %s\n%s\n\n' "$1" "$(sed 's/^/    /' <<< "$output")"
  printf '```text\n$ %s\n%s\n```\n\n' "$1" "$output" >> "$md"
}

# snapshot: the Rollout's status in one call: hash|phase|abort|step|updated|available|stable|revision. The API leaves
# out a field while it is 0 or false, hence the | between them.
snapshot() {
  ro '{.status.currentPodHash}|{.status.phase}|{.status.abort}|{.status.currentStepIndex}|{.status.updatedReplicas}|{.status.availableReplicas}|{.status.stableRS}|{.metadata.annotations.rollout\.argoproj\.io/revision}'
}

# runs <hash> <revision>: the analysis runs of one release, in step order, one line each: name|phase|ok|errors. A
# version shipped again (the demo run twice) keeps its hash, and its old runs, but gets a new revision, which is in
# each run's name: <rollout>-<hash>-<revision>-<step>.
runs() {
  kubectl -n "$ns" get analysisruns -l "rollouts-pod-template-hash=$1" \
    -o jsonpath='{range .items[*]}{.metadata.name}|{.status.phase}|{.status.metricResults[0].successful}|{.status.metricResults[0].error}{"\n"}{end}' \
    | grep "^$rollout-$1-$2-" | sort || true
}

# current_runs: the names of the analysis runs of the release in progress.
current_runs() {
  local hash revision
  IFS='|' read -r hash _ _ _ _ _ _ revision <<< "$(snapshot)"
  runs "$hash" "$revision" | cut -d'|' -f1
}

# canary_up: during the bad release, once the new version has a Ready pod: records what Kubernetes sees, and what a
# user gets from that pod. Returns at once while no pod of the new version is Ready yet. Uses watch's $hash.
canary_up() {
  local pod ip readyz page get
  read -r pod ip < <(kubectl -n "$ns" get pods -l "rollouts-pod-template-hash=$hash" \
    -o jsonpath='{range .items[*]}{.metadata.name} {.status.podIP} {.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' \
    | awk '$3 == "True" { print $1, $2; exit }') || true
  [[ -n "${pod:-}" ]] || return 0
  canary_seen=yes
  # Straight to the pod's address: the canary Service follows the new pods a moment later.
  get="kubectl -n dev exec $client -- curl -s -o /dev/null -w %{http_code}"
  readyz=$($get "http://$ip:9898/readyz") || true
  page=$($get -A Mozilla/5.0 "http://$ip:9898/") || true
  [[ "$readyz" == 200 && "$page" == 500 ]] \
    || die "the new version's pod $pod answered /readyz ${readyz:-nothing} and its page ${page:-nothing}, not 200 and 500"
  {
    printf '```\n\nThe new version'"'"'s pod, as soon as it was Ready (the table goes on below):\n\n```text\n'
    printf '$ kubectl -n prod get pods -l rollouts-pod-template-hash=%s\n%s\n' "$hash" \
      "$(kubectl -n "$ns" get pods -l "rollouts-pod-template-hash=$hash" 2>&1)"
    printf '$ %s http://%s:9898/readyz\n%s\n' "$get" "$ip" "$readyz"
    printf '$ %s -A Mozilla/5.0 http://%s:9898/\n%s\n```\n\n```text\nseconds  state\n' "$get" "$ip" "$page"
  } >> "$md"
  echo "    (the new version's pod $pod is Ready: /readyz $readyz, page $page; recorded)"
}

# watch <promoted|aborted> <hash before the change>: prints and records each change of state until the release ends,
# and stops the demo unless it ends as expected. Sets $elapsed (seconds to the end) and $aborted_at.
watch() {
  local want=$1 before=$2 line last="" outcome="" hash phase abort step updated available stable revision analysis
  start=$SECONDS aborted_at=""
  printf '```text\nseconds  state\n' >> "$md"
  while :; do
    IFS='|' read -r hash phase abort step updated available stable revision <<< "$(snapshot)"
    # The controller needs a moment to see the change: until then the status still describes the old version.
    if [[ -n "$hash" && "$hash" != "$before" ]]; then
      analysis=$(runs "$hash" "$revision" | tail -1 \
        | awk -F'|' 'NF { printf "analysis %s, %d ok, %d errors", ($2 == "" ? "Pending" : $2), $3, $4 }')
      if [[ "$abort" == "true" ]]; then
        step=aborted aborted_at=${aborted_at:-$((SECONDS - start))}
        [[ "${updated:-0}" != 0 ]] || outcome=aborted
      else
        step=${step_names[${step:-0}]:-step $step}
        [[ "$phase" != "Healthy" || "$stable" != "$hash" ]] || outcome=promoted
      fi
      line=$(printf '%-17s new version: %s of %s pods; available: %s   %s' "$step" "${updated:-0}" "$replicas" \
        "${available:-0}" "$analysis")
      if [[ "$line" != "$last" ]]; then
        printf '%7s  %s\n' "$((SECONDS - start))" "$line" | tee -a "$md"
        last=$line
      fi
      if [[ -n "$outcome" ]]; then
        elapsed=$((SECONDS - start))
        case $outcome in
          promoted) line="done: the new version is the stable one, on all $replicas pods" ;;
          aborted) line="done: the new version has no pods left; the stable one has all $replicas" ;;
        esac
        printf '%7s  %s\n```\n\n' "$elapsed" "$line" >> "$md"
        printf '%7s  %s\n' "$elapsed" "$line"
        [[ "$outcome" == "$want" ]] || die "the release was $outcome, expected $want: $(ro '{.status.message}')"
        return
      fi
      if [[ "$want" == aborted && -z "${canary_seen:-}" && "${updated:-0}" -ge 1 ]]; then canary_up; fi
    fi
    (( SECONDS - start < timeout )) || die "no outcome after ${timeout}s: ${last:-the controller has not seen the change}"
    sleep 1
  done
}

# traffic <from> <to>: what the client got between two times (epoch seconds, both included).
traffic() {
  kubectl -n dev logs "$client" | awk -v from="$1" -v to="$2" '$1 >= from && $1 <= to {
      n++; if ($2 != "200") { bad++; codes[$2]++ } }
    END { printf "%d requests, %d not 200", n, bad
          for (c in codes) printf " (HTTP %s: %d)", c, codes[c] }'
}

# answered: the pod behind each successful analysis request of the release in progress: podinfo puts the pod's name
# in the page title.
answered() {
  local run
  for run in $(current_runs); do
    kubectl -n "$ns" get analysisrun "$run" -o jsonpath='{range .status.metricResults[0].measurements[*]}{.value}{"\n"}{end}'
  done | grep -o '<title>[^<]*' | cut -c8- || true
}

# set_env <JSON list of env vars>: changes the live Rollout's podinfo container env, as a synced commit would.
set_env() {
  kubectl -n "$ns" patch rollout "$rollout" --type json \
    -p "[{\"op\":\"replace\",\"path\":\"/spec/template/spec/containers/0/env\",\"value\":$1}]" >/dev/null
}

log "starting the client that loads prod's page over and over ($traffic)"
kubectl delete -f "$traffic" --ignore-not-found --wait=true >/dev/null
kubectl apply -f "$traffic" >/dev/null
kubectl -n dev wait --for=condition=Ready "pod/$client" --timeout=120s >/dev/null
sleep 3
warmup=$(traffic 0 "$(date +%s)")
[[ "$warmup" =~ ^[1-9][0-9]*\ requests,\ 0\ not\ 200$ ]] || die "the client is not getting answers before any release: $warmup"
release0=$(ro '{.status.stableRS}')

heading "Release 1: a good release, promoted on its own"
note "The change: the page message, from \`prod\` to \`prod, release 1\`. Nothing else, and no one approves a step."
t0=$(date +%s)
set_env '[{"name":"PODINFO_UI_MESSAGE","value":"prod, release 1"}]'
watch promoted "$release0"
release1=$(ro '{.status.stableRS}')
promoted_in=$elapsed traffic1=$(traffic "$t0" "$(date +%s)")
note "Promoted ${promoted_in} s after the change, with two analysis runs passed. What the client got meanwhile:" \
  "${traffic1}."
shown "kubectl -n dev exec $client -- curl -s http://podinfo-stable.prod.svc.cluster.local:9898/api/info | grep -E '\"(message|version)\"'"
# The analysis must have checked the new version's pods and no others: that is what makes its verdict mean anything.
pods=$(answered)
[[ "$(grep -c "^podinfo-$release1-" <<< "$pods")" -ge 12 ]] && ! grep -qv "^podinfo-$release1-" <<< "$pods" \
  || die "the analysis did not check release 1's pods only:"$'\n'"$pods"
note "Every analysis request reached a pod of release 1 (\`$release1\`) through the canary Service. Requests per pod," \
  "from the page title, where podinfo puts the pod's name:"
printf '```text\n%s\n```\n\n' "$(sort <<< "$pods" | uniq -c)" >> "$md"
printf '    analysis requests per pod:\n%s\n' "$(sort <<< "$pods" | uniq -c | sed 's/^/    /')"

heading "Release 2: a bad release, aborted on its own"
note "The change: the page message again, and \`PODINFO_UI_PATH=/srv/ui\`, a folder this image does not have" \
  "(podinfo keeps its page in ./ui). The pods start, \`/healthz\` and \`/readyz\` answer 200, so Kubernetes marks" \
  "them Ready. The page answers 500."
t1=$(date +%s)
set_env '[{"name":"PODINFO_UI_MESSAGE","value":"prod, release 2"},{"name":"PODINFO_UI_PATH","value":"/srv/ui"}]'
watch aborted "$release1"
abort_at=$aborted_at gone_at=$elapsed traffic2=$(traffic "$t1" "$(date +%s)")
[[ "$(ro '{.status.stableRS}')" == "$release1" ]] || die "after the abort, the stable version is not release 1"
note "Aborted ${abort_at} s after the change; the pod of release 2 was gone ${gone_at} s after it. What the client" \
  "got meanwhile: ${traffic2}. Release 1 kept serving throughout; only the one pod of release 2 answered 500, while" \
  "it existed."
shown "kubectl -n prod get rollout podinfo -o jsonpath='{.status.message}'"
shown "kubectl -n prod get analysisrun $(current_runs | tr '\n' ' ')-o custom-columns='RUN:.metadata.name,PHASE:.status.phase,MEASUREMENTS:.status.metricResults[0].measurements[*].phase'"
shown "kubectl -n prod get analysisrun $(current_runs | tail -1) -o jsonpath='{.status.message}'"
shown "kubectl -n prod get pods -L rollouts-pod-template-hash"
shown "kubectl -n argocd get application podinfo-prod -o jsonpath='{.status.sync.status}/{.status.health.status}'"
note "Argo CD shows prod Degraded: the Rollout still asks for release 2, which it refused to roll out. When the bad" \
  "release came from Git, the fix is a \`git revert\` of that commit and a sync: docs/revert-demo.md shows it once." \
  "Here the change was made directly, so syncing prod to Git is enough."

heading "Back to Git: make sync-prod"
note "Git still declares the original page message. Syncing prod applies it: a third release, through the same steps."
t2=$(date +%s) release2=$(ro '{.status.currentPodHash}')
scripts/sync.sh podinfo-prod > /dev/null 2>&1 &
sync_pid=$!
watch promoted "$release2"
wait "$sync_pid" || die "make sync-prod failed"
traffic3=$(traffic "$t2" "$(date +%s)")
note "Promoted ${elapsed} s after the sync started. What the client got meanwhile: ${traffic3}."
shown "kubectl -n argocd get application podinfo-prod -o jsonpath='{.status.sync.status}/{.status.health.status}'"

# The client's average rate over the whole demo, and podinfo's version from the image Git declares.
rate=$(kubectl -n dev logs "$client" | awk 'NR == 1 { first = $1 } { n++; last = $1 }
  END { printf "%.1f", n / (last - first + 1) }')
podinfo_version=$(ro '{.spec.template.spec.containers[0].image}' | sed -E 's/^[^:]+:([^@]+).*/\1/')

{
  printf '# Canary demo\n\n'
  printf 'Recorded by `make canary-demo` (scripts/canary-demo.sh) on %s: kind, Kubernetes %s, Argo CD %s,\n' \
    "$(date -u '+%Y-%m-%d %H:%M UTC')" "$KUBERNETES_VERSION" "$ARGOCD_VERSION"
  printf 'Argo Rollouts %s, podinfo %s.\n\n' "$ARGO_ROLLOUTS_VERSION" "$podinfo_version"
  printf '%s\n' "prod runs podinfo as an Argo Rollouts canary: $replicas pods, and each release goes 20 percent, analysis," \
    "50 percent, analysis, 100 percent. The analysis (workloads/podinfo/overlays/prod/analysis-template.yaml) loads the" \
    "page from the new version's pods six times, five seconds apart, on a new connection each time; three errors in a" \
    "row abort the release. A client loaded the page through the podinfo Service for the whole demo, as users would:" \
    "one request after another, half a second apart ($rate a second on average)." \
    "" \
    "| Release | Outcome, with no one approving a step | Time from the change | What the client got |" \
    "|---|---|---|---|" \
    "| 1: new page message | promoted | ${promoted_in} s | ${traffic1} |" \
    "| 2: page folder missing | aborted; release 1 kept serving | aborted at ${abort_at} s, its pod gone at ${gone_at} s | ${traffic2} |" \
    "| back to Git (make sync-prod) | promoted | ${elapsed} s | ${traffic3} |"
  cat "$md"
} > "$out"
log "recorded in $out"
