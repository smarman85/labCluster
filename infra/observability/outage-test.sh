#!/usr/bin/env bash
# Does an otel-tail outage lose logs? Writes one numbered line a second, stops otel-tail for a while,
# then counts what reached ClickHouse. Usage: outage-test.sh [minutes down, default 7]
set -euo pipefail
minutes=${1:-7}
run=outage-$(date +%s)
k() { kubectl --context k3d-lab "$@"; }
app() { k patch application observability -n argocd --type merge -p "$1" >/dev/null; }

restore() {
  k scale statefulset otel-tail -n observability --replicas=1 >/dev/null || true
  app '{"spec":{"syncPolicy":{"automated":{"prune":true,"selfHeal":true}}}}' || true
  k delete pod "$run" -n default --ignore-not-found --wait=false >/dev/null || true
}
trap restore EXIT

echo "==> Writing numbered log lines ($run)"
k run "$run" -n default --image=rancher/mirrored-library-busybox:1.36.1 --restart=Never -- \
  sh -c "i=0; while true; do i=\$((i+1)); echo $run line=\$i; sleep 1; done" >/dev/null
k wait pod "$run" -n default --for=condition=Ready --timeout=120s >/dev/null
sleep 30

echo "==> Stopping otel-tail for $minutes minutes (Argo CD's auto-sync is off until the test ends)"
app '{"spec":{"syncPolicy":{"automated":null}}}'
k scale statefulset otel-tail -n observability --replicas=0 >/dev/null
k wait pod otel-tail-0 -n observability --for=delete --timeout=120s >/dev/null
sleep $((minutes * 60))

echo "==> Starting it again, and giving the agents 90 seconds to catch up"
k scale statefulset otel-tail -n observability --replicas=1 >/dev/null
k rollout status statefulset otel-tail -n observability --timeout=180s >/dev/null
sleep 90

read -r first last unique total <<<"$(k exec -n observability clickhouse-0 -- clickhouse client --query "
  SELECT min(n), max(n), uniqExact(n), count() FROM (
    SELECT toUInt32OrZero(extract(Body, 'line=([0-9]+)')) AS n FROM otel.otel_logs WHERE Body LIKE '$run line=%')")"
expected=$((last - first + 1))
echo
echo "Lines $first to $last: expected $expected, arrived $unique, lost $((expected - unique)), duplicated $((total - unique))"
[ "$last" -gt $((minutes * 60)) ] || { echo "FAIL: nothing arrived after the outage" >&2; exit 1; }
[ "$unique" -eq "$expected" ] || { echo "FAIL: logs were lost" >&2; exit 1; }
echo "OK: nothing lost"
