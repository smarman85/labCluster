# Observability

Logs, metrics, traces and Kubernetes events in one database: OpenTelemetry → ClickHouse → Grafana.

```mermaid
flowchart LR
    pods["pods: logs, metrics"] --> agent
    apps["apps and Istio: OTLP"] --> agent
    agent["otel-agent<br/>one per node"] --> tail["otel-tail<br/>samples traces, queues on disk"]
    events["Kubernetes events"] --> tail
    tail --> ch[("ClickHouse<br/>kept 3 days")] --> grafana["Grafana"]
```

## Install

Commit and push first: both tools deploy `manifests/` from `main`. Pick one.

```sh
make observability-argocd     # or: make observability-flux
make observability-password   # Grafana's admin password
make observability-istio      # optional: traces from the Istio gateway (upgrades istiod)
```

Grafana: http://grafana.localhost:8080 (`admin`). It needs about 2 GB of memory in total, and internet
access when Grafana starts, to download the ClickHouse plugin.

`secrets.sh` creates the passwords once; they aren't in Git. ClickHouse and Grafana read them at start.

## Look at the data

In Grafana, open **Explore** and pick the ClickHouse data source. Tables are in the `otel` database:

| Table | Contents |
|---|---|
| `otel_logs` | Container logs |
| `otel_traces` | Traces |
| `otel_metrics_gauge`, `otel_metrics_sum`, `otel_metrics_histogram` | Metrics |
| `otel_k8s_events` | Kubernetes events |

```sql
-- Which namespaces log the most
SELECT ResourceAttributes['k8s.namespace.name'] AS ns, count() AS lines
FROM otel.otel_logs WHERE Timestamp > now() - INTERVAL 1 HOUR GROUP BY ns ORDER BY lines DESC
```

## Alerts

`manifests/grafana/alerts.yaml`, shown in Grafana under **Alerting → Alert rules**. They only show there:
nothing sends notifications yet.

## Send traces from an app

Set `OTEL_EXPORTER_OTLP_ENDPOINT` to `http://otel-agent.observability:4317` (gRPC) or `:4318` (HTTP).

## Compared with work

Modelled on `otel-sandbox` and `clickhouse-test` in `MCS/gitops-platform`.

| | Work | Here |
|---|---|---|
| ClickHouse | Altinity operator, FIPS image | One StatefulSet |
| Sampling tier | 3 replicas, 5% of healthy traces | 1 replica, keeps everything |
| Kubernetes events | Own collector | Read by `otel-tail` |
| Namespaces collected | Fixed list | All |
| Grafana login | Entra ID | Local admin |
