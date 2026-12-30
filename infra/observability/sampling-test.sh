#!/usr/bin/env bash
# What does trace sampling do to an error rate? Sends 1,000 requests to sample-app (970 healthy, 20 slow,
# 10 errors), then works out the error rate from Istio's metrics and from the traces that were kept.
# Anything else using sample-app meanwhile, such as an open browser tab, is counted in both.
set -euo pipefail
url=http://sample-app.localhost:8080
k() { kubectl --context k3d-lab "$@"; }
q() { k exec -n observability clickhouse-0 -- clickhouse client --query "$1"; }
send() { # send <count> <path>
  seq "$1" | xargs -P 20 -I{} curl -s -o /dev/null --max-time 10 "$url$2"
}

config=$(k get statefulset otel-tail -n observability -o jsonpath='{.spec.template.spec.volumes[?(@.name=="config")].configMap.name}')
percent=$(k get configmap "$config" -n observability -o jsonpath='{.data.config\.yaml}' | awk '/sampling_percentage:/ {print $2}')
echo "==> Healthy traces kept, according to the live config: $percent%"

# The 2-second gaps are for the cluster's clock, which stamps the traces and can differ from this one.
start=$(date +%s)
sleep 2
echo "==> Sending 1,000 requests"
send 970 /version
send 20 /delay/2
send 10 /status/500
sleep 2
end=$(date +%s)

echo "==> Waiting 100 seconds: metrics are collected once a minute, and traces are held for 10 seconds"
sleep 100

# The counters only go up, so: the first reading after the traffic, minus the last one before it.
read -r m_total m_errors <<<"$(q "
  SELECT sum(d), sumIf(d, code >= '500') FROM (
    SELECT Attributes['response_code'] AS code, Attributes AS a, ResourceAttributes AS r,
      argMinIf(Value, TimeUnix, TimeUnix >= toDateTime($end)) - argMaxIf(Value, TimeUnix, TimeUnix < toDateTime($start)) AS d
    FROM otel.otel_metrics_sum
    WHERE MetricName = 'istio_requests_total' AND Attributes['destination_service_name'] = 'sample-app'
      AND TimeUnix > toDateTime($start) - INTERVAL 5 MINUTE
    GROUP BY a, r, code)")"
read -r t_total t_errors <<<"$(q "
  SELECT uniqExact(TraceId), uniqExactIf(TraceId, StatusCode = 'Error') FROM otel.otel_traces
  WHERE Timestamp >= toDateTime($start) AND Timestamp < toDateTime($end)
    AND SpanAttributes['http.url'] LIKE '$url/%'")"

row() { awk -v n="$1" -v t="$2" -v e="$3" 'BEGIN {printf "%-22s %9d %7d %10.1f%%\n", n, t, e, t ? 100 * e / t : 0}'; }
echo
printf '%-22s %9s %7s %11s\n' "" requests errors "error rate"
row "Metrics (every one)" "$m_total" "$m_errors"
row "Traces (kept ones)" "$t_total" "$t_errors"
