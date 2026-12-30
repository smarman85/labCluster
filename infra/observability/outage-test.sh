#!/usr/bin/env bash
# Does an otel-tail outage lose logs? Writes one numbered line a second, stops otel-tail for a while,
# then counts what reached ClickHouse. Usage: outage-test.sh [--restart-agent] [minutes down, default 7]
#
# --restart-agent: 3 minutes in, also removes the agent from the test pod's node, starts a second
# numbered pod there while no agent is running, then lets the agent come back.
set -euo pipefail
restart_agent=false
if [ "${1:-}" = --restart-agent ]; then restart_agent=true; shift; fi
minutes=${1:-7}
if $restart_agent && [ "$minutes" -lt 5 ]; then echo "--restart-agent needs at least 5 minutes" >&2; exit 1; fi
run=outage-$(date +%s)
k() { kubectl --context k3d-lab "$@"; }
app() { k patch application observability -n argocd --type merge -p "$1" >/dev/null; }

# Keeps the agent off one node. OnDelete stops the change from restarting the agents on other nodes.
hold_agent() {
  k patch daemonset otel-agent -n observability -p '{"spec":{"updateStrategy":{"type":"OnDelete","rollingUpdate":null},
    "template":{"spec":{"affinity":{"nodeAffinity":{"requiredDuringSchedulingIgnoredDuringExecution":{"nodeSelectorTerms":[
      {"matchExpressions":[{"key":"kubernetes.io/hostname","operator":"NotIn","values":["'"$1"'"]}]}]}}}}}}}' >/dev/null
}
release_agent() {
  k patch daemonset otel-agent -n observability \
    -p '{"spec":{"updateStrategy":{"type":"RollingUpdate"},"template":{"spec":{"affinity":null}}}}' >/dev/null
}

restore() {
  if $restart_agent; then release_agent || true; fi
  k scale statefulset otel-tail -n observability --replicas=1 >/dev/null || true
  app '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}' || true
  k delete pod "$run" "$run-new" -n default --ignore-not-found --wait=false >/dev/null || true
}
trap restore EXIT

# start_pod <name> [node]
start_pod() {
  local overrides='{}'
  if [ -n "${2:-}" ]; then overrides='{"spec":{"nodeName":"'"$2"'"}}'; fi
  k run "$1" -n default --image=rancher/mirrored-library-busybox:1.36.1 --restart=Never --overrides="$overrides" -- \
    sh -c "i=0; while true; do i=\$((i+1)); echo $1 line=\$i; sleep 1; done" >/dev/null
  k wait pod "$1" -n default --for=condition=Ready --timeout=120s >/dev/null
}

# check <name> <lowest last line that proves logs arrived after the outage>
# Late isn't lost, so this asks again for up to 5 minutes: after a long outage an agent can take about 2
# minutes to try the connection again, and each waiting batch up to 45 seconds more.
failed=false
check() {
  local last unique total missing give_up=$((up_at + 300))
  while true; do
    count "$1"
    if [ "$last" -gt "$2" ] && [ "$unique" -eq "$last" ]; then break; fi
    if [ "$SECONDS" -ge "$give_up" ]; then break; fi
    sleep 15
  done
  echo "$1: wrote $last, arrived $unique, lost $((last - unique)), duplicated $((total - unique)) ($((SECONDS - up_at))s after the restart)"
  if [ "$last" -le "$2" ]; then echo "  FAIL: nothing arrived after the outage"; failed=true; fi
  if [ "$unique" -ne "$last" ]; then echo "  FAIL: logs were lost. First missing lines: $missing"; failed=true; fi
}

# Sets check's variables.
count() {
  read -r last unique total missing <<<"$(k exec -n observability clickhouse-0 -- clickhouse client --query "
    SELECT max(n), uniqExact(n), count(), if(max(n) = 0, '-', arrayStringConcat(arraySlice(arrayFilter(
      x -> NOT has(groupUniqArray(n), x), range(1, max(n) + 1)), 1, 10), ',')) FROM (
      SELECT toUInt32OrZero(extract(Body, 'line=([0-9]+)')) AS n FROM otel.otel_logs WHERE Body LIKE '$1 line=%')")"
}

echo "==> Writing numbered log lines ($run)"
start_pod "$run"
sleep 30

echo "==> Stopping otel-tail for $minutes minutes (Argo CD's auto-sync is off until the test ends)"
app '{"spec":{"syncPolicy":{"automated":null}}}'
k scale statefulset otel-tail -n observability --replicas=0 >/dev/null
k wait pod otel-tail-0 -n observability --for=delete --timeout=120s >/dev/null
down_since=$SECONDS

if $restart_agent; then
  sleep 180
  node=$(k get pod "$run" -n default -o jsonpath='{.spec.nodeName}')
  agent=$(k get pods -n observability -l app.kubernetes.io/name=otel-agent --field-selector "spec.nodeName=$node" -o name)
  echo "==> Removing the agent from $node, and starting $run-new there"
  hold_agent "$node"
  k wait "$agent" -n observability --for=delete --timeout=120s >/dev/null
  start_pod "$run-new" "$node"
  new_since=$SECONDS
  sleep 20
  echo "==> Letting the agent come back"
  release_agent
  k rollout status daemonset otel-agent -n observability --timeout=180s >/dev/null
fi
left=$((minutes * 60 - (SECONDS - down_since)))
if [ "$left" -gt 0 ]; then sleep "$left"; fi

echo "==> Starting it again, and waiting for the agents to catch up (up to 5 minutes)"
up_at=$SECONDS
k scale statefulset otel-tail -n observability --replicas=1 >/dev/null
k rollout status statefulset otel-tail -n observability --timeout=180s >/dev/null

echo
check "$run" $((minutes * 60))
if $restart_agent; then check "$run-new" $((up_at - new_since)); fi
if $failed; then exit 1; fi
echo "OK: nothing lost"
