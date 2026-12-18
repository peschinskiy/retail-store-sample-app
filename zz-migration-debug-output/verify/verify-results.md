# Checks after the rollout

The checks ran in Datadog (datadoghq.eu) and the cluster after each workload's rollout (times in
[`../rollout-times.env`](../rollout-times.env)). A final snapshot ran on 2026-12-18 at about 16:45Z, over the
previous 3 hours. The traffic came from inside the cluster: `kubectl exec deploy/checkout -- node -e 'fetch(...)'`,
20 or 30 rounds per workload.

## Install

| Check                                 | Result                                                                                                                                                    |
| ------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Install script exit code              | 0                                                                                                                                                         |
| Collectors                            | `daemon` DaemonSet and `cluster` Deployment running, no restarts. The daemon Service has `internalTrafficPolicy: Local`                                   |
| `Instrumentation`                     | 7 `env` variables, `tracecontext` and `baggage`, `parentbased_always_on`, `deployment.environment.name=sandbox`, `k8s.cluster.name=retail-store-minikube` |
| `datadog-secret`                      | Keys `api-key` and `dd-site`. The values weren't read                                                                                                     |
| OTLP endpoint from an application pod | `HTTP 200 {"partialSuccess":{}}` for an empty `POST /v1/traces` to the daemon Collector                                                                   |
| Host metrics                          | Host `minikube-retail-store-minikube`, `env:sandbox`                                                                                                      |
| kubelet and cAdvisor metrics          | 25 pods                                                                                                                                                   |
| Collector internal metrics (C-08)     | `otelcol_process_uptime` with `k8s.cluster.name` and `env`. The `otlp_http` exporter sent 1,006,993 metric points in 3 hours, **0 failed**                |

## Each workload

The `trace.*` counts were read once each workload's traffic stopped. Each matched the number of requests sent, so no
request was lost or counted twice.

| Workload         | Traffic                                     | Traces                                                                                                                                                                 | Metrics                                                    | Logs                                                                                                                                                                |
| ---------------- | ------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| catalog (canary) | 30 × 4 routes (200, 200, 200, 404)          | `trace.http.server.request.hits` = 30 per route, `trace.mysql.query.hits` with `env:sandbox`, `version:1.6.3`. Host, container, pod and `kube_*` tags on the spans     | No Go runtime metrics (the app creates no `MeterProvider`) | `catalog` with source `go`, `catalog-mysql` with source `mysql`                                                                                                     |
| carts            | 30 × (GET 200, POST item 201, GET 200)      | 30 per route. DynamoDB spans (`aws-sdk-2.2`) from the starter SDK; the log line `Registered the OpenTelemetry SDK as the global instance` precedes the DynamoDB client | `jvm.*` with `version:otel` (the locally built image)      | Through the filelog receiver only                                                                                                                                   |
| orders           | 30 × (POST 200, GET 200)                    | 30 per route, JDBC spans                                                                                                                                               | `jvm.*`                                                    | `orders` source `java`, `orders-postgresql` source `postgresql`, `orders-rabbitmq` source `rabbitmq`. **Every POST logged a RabbitMQ `ACCESS_REFUSED`** (see below) |
| checkout         | 30 × (update 201, get 200, submit 201)      | 30 per route. A submit trace holds 21 checkout spans and 5 orders spans: the context crosses services                                                                  | Node.js runtime metrics                                    | `checkout` source `nodejs`, `checkout-redis` source `redis`                                                                                                         |
| ui               | 20 × 4 pages, then 10 × a real product page | home, catalog, cart 20 each, `catalog/{id}` 30. WebFlux server spans and OkHttp client spans. A `/home` trace holds ui, catalog and carts                              | `jvm.*` with `version:1.6.3`                               | `ui` source `java`                                                                                                                                                  |

Each pod got the `OTEL_*` variables from the Operator, no init container, no `NODE_OPTIONS` or `JAVA_TOOL_OPTIONS`:
[`../after/cluster/otel-env-by-pod.yaml`](../after/cluster/otel-env-by-pod.yaml).

## Final snapshot (3 hours to about 16:45Z)

`trace.http.server.request.hits` by service, which includes the calls from ui and checkout to the other services:
carts 639, orders 516, checkout 504, ui 491, catalog 271. `trace.http.server.request.errors`: ui 20, the 500s
for the made-up product ID `p1`.

Log lines with the default source `otlp_log_ingestion` (no `datadog.log.source` annotation) from the application
services: **0 after 15:35Z**. The earlier ones come from the pods that ran before each rollout. Duplicates from the
SDKs would show as `otlp_log_ingestion` lines from the new pods: there are none (`OTEL_LOGS_EXPORTER=none`).

## Cross-checks

- [`../diff/branch-manifests-vs-cluster.diff`](../diff/branch-manifests-vs-cluster.diff) is empty: the cluster runs
  the branch.
- [`../before/repo-rendered/diff-against-cluster.txt`](../before/repo-rendered/diff-against-cluster.txt) is empty:
  `main` renders the pod templates that ran before the rollout.
- No pod restarted after the rollout, except `orders-rabbitmq` once during its own startup (`.erlang.cookie`
  `eacces` on the new `emptyDir`, then started).

## Problems found

- **orders can't publish to RabbitMQ. This is an environment issue, not caused by the migration.** The
  `orders-rabbitmq` Secret, created at 14:34Z from `main`, has no keys: the chart defaults
  `app.messaging.rabbitmq.secret.username` and `password` to `""`, and `helmfile.yaml` doesn't set them. RabbitMQ
  only creates `guest`, and refuses `user ''` with a blank password. The HTTP response is still 200, so the
  `trace.*` error metrics don't show it, only the logs. The first rollout check missed it for this reason.
- **Java stack traces become one log line per frame.** The filelog receiver doesn't join multi-line entries: the 36
  failed publishes above produced 5,761 `at ...` lines in 3 minutes, and ui's 20 `HTTPError`s about 3,000.

## Not checked

- The Collector's debug exporter in the cluster: the counts in Datadog replaced it.
- RabbitMQ spans: the Spring Boot starter has no RabbitMQ instrumentation, and no message was published anyway (see
  above).
- Logs linked to traces: skipped (see the pull request).
- carts' DynamoDB integration test without dummy AWS credentials: it fails the same way on `main`.
