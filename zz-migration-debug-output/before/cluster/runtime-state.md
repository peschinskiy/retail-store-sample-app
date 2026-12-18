# Runtime state before the migration

Captured on 2026-12-18 between 14:34Z (the baseline was applied) and 15:16Z (the install), with read-only `kubectl`
and `helm` commands and by reading the repository at
[`d7a380b`](https://github.com/peschinskiy/retail-store-sample-app/commit/d7a380b843e0759e58754f74188ea18252a51415).
The pods of that time are gone. Their specs are kept in the revision-1 ReplicaSets and controller revisions of this
folder, and [`../repo-rendered/diff-against-cluster.txt`](../repo-rendered/diff-against-cluster.txt) shows that `main`
renders exactly these pod templates.

## Cluster

minikube v1.39.0, one arm64 node, Kubernetes v1.37.

| Component                       | State                                                                                                                                                                                                                                                                    |
| ------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Datadog Agent, Datadog Operator | None. No `datadogagents` CRD, no Agent image, no Datadog Secret                                                                                                                                                                                                          |
| OpenTelemetry Operator          | None. No `instrumentations` or `opentelemetrycollectors` CRD                                                                                                                                                                                                             |
| OpenTelemetry Collector         | None                                                                                                                                                                                                                                                                     |
| cert-manager, Argo CD, Flux     | None                                                                                                                                                                                                                                                                     |
| Helm releases                   | None                                                                                                                                                                                                                                                                     |
| Applications (`default`)        | `ui`, `catalog`, `carts`, `checkout`, `orders` 1.6.3, and MySQL, PostgreSQL, RabbitMQ, Redis, DynamoDB Local. Applied with `helmfile template` and `kubectl apply` from `src/app/helmfile.yaml`: Helm labels, no Helm release, a `last-applied-configuration` annotation |

## SDKs and effective state of each process

Every process had exactly one OpenTelemetry SDK, and none had a Datadog SDK, a `-javaagent`, or a `DD_*` variable.
The three Java Dockerfiles set an empty `JAVA_TOOL_OPTIONS`.

| Workload   | Runtime                        | SDK and instrumentation                                                                                                                     | Effective state                                                                                                                             |
| ---------- | ------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| `ui`       | Java, Spring Boot              | `opentelemetry-spring-boot-starter` 2.17.0 and `opentelemetry-aws-resources`. `OkHttpTelemetry` built from the `OpenTelemetry` bean         | SDK off: `otel.sdk.disabled: true` in `application.yml`, and no `OTEL_*` variable. No telemetry                                             |
| `carts`    | Java, Spring Boot              | Starter 2.17.0 and `opentelemetry-aws-sdk-2.2-autoconfigure` (DynamoDB)                                                                     | SDK off, the same way. No telemetry                                                                                                         |
| `orders`   | Java, Spring Boot              | Starter 2.17.0 and `aws-sdk-2.2-autoconfigure`                                                                                              | SDK off, the same way. No telemetry                                                                                                         |
| `catalog`  | Go, OpenTelemetry Go SDK v1.44 | `initTracer` in `main.go`: OTLP/HTTP trace exporter, X-Ray ID generator, EC2 resource detector. `otelgin`, the GORM plugin with metrics off | The tracer starts only when `OTEL_SERVICE_NAME` is set, and it wasn't. No telemetry                                                         |
| `checkout` | Node.js 20.20.2, NestJS        | `NodeSDK` in `tracing.ts`: OTLP/HTTP trace exporter, `auto-instrumentations-node`, X-Ray ID generator                                       | The SDK started and exported to the default `localhost:4318`, which doesn't exist, as `unknown_service:node`. No telemetry arrived anywhere |

Every application also exposes Prometheus metrics, and nothing scraped them.

## Datadog

Nothing reported: no APM service, no host, no logs for this cluster. `service`, `env`, and `version` weren't set, so
there were no operation names to compare. The baseline is "no telemetry".

## Configuration outside this cluster, left unchanged

- Docker Compose: `src/app/docker-compose.tracing.yml` and `otel-collector-config.yml` export to Jaeger, which the
  end-to-end tests check.
- EKS Terraform: the ADOT EKS add-on, its Collector, and an `Instrumentation`, exporting to AWS X-Ray.
- ECS Terraform: an ADOT sidecar, exporting to X-Ray.
