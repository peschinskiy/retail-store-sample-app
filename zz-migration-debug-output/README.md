# Debug data of the OpenTelemetry migration dry run

> [!NOTE]
> Debug data, not part of the change, kept as a record of the migration. Nothing in the application reads this
> folder. The change is in `src/`, `src/app/opentelemetry/`, and `README.md`.

This folder records the dry run that moved the minikube deployment of the retail store sample app to upstream
OpenTelemetry exporting to Datadog. The method was the guide
[`ADAPT-EXISTING-CONFIG.md`](https://github.com/DataDog/opentelemetry-examples/blob/146dc86a9cb7d17b2c12e0be9d2ab32dbe09fe22/guides/kubernetes/configuration/opentelemetry-kube-stack/ddot/ADAPT-EXISTING-CONFIG.md)
at `146dc86`, upstream target, followed by a coding agent (Claude Code).

## Setup

|                    |                                                                                                                                                                                                                                                                         |
| ------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Cluster            | minikube v1.39.0, docker driver on colima (macOS), containerd, one arm64 node, Kubernetes v1.37.0                                                                                                                                                                       |
| Datadog            | Site `datadoghq.eu`, no Datadog Agent. Cluster `retail-store-minikube`, environment `sandbox`                                                                                                                                                                           |
| Collector topology | `daemon` Collector (DaemonSet) and `cluster` Collector of the OpenTelemetry Kube Stack chart 0.29.0, image `otel/opentelemetry-collector-contrib:0.166.0`, OpenTelemetry Operator 0.162.0, cert-manager v1.21.3. Export with `otlp_http` to `https://otlp.datadoghq.eu` |
| Install            | The guide's `install` script v0.1.1, `DD_INSTALL_FLOW=upstream`, with the overlay `src/app/opentelemetry/values.minikube.yaml`                                                                                                                                          |
| Applications       | 1.6.3, except carts, built from this branch into minikube as `retail-store-sample-cart:otel`. SDKs: Spring Boot starter 2.17.0, OpenTelemetry Go SDK v1.44, `NodeSDK` on Node.js 20.20.2                                                                                |
| Traffic            | Requests from inside the cluster, `kubectl exec deploy/checkout -- node -e 'fetch(...)'`                                                                                                                                                                                |
| Variables          | [`env.sh`](env.sh). Rollout times: [`rollout-times.env`](rollout-times.env)                                                                                                                                                                                             |

## Folder map

| Path                                                   | Content                                                                                                                                                                                                                                                                                |
| ------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| [`before/cluster/`](before/cluster/)                   | `runtime-state.md`: the inventory before the migration. The revision-1 ReplicaSets and controller revisions, which keep the pod specs of that time                                                                                                                                     |
| [`before/repo-rendered/`](before/repo-rendered/)       | `main` (`d7a380b`) rendered by `helmfile template`, the names of its Secrets, and `diff-against-cluster.txt`: empty, so `main` reproduces the cluster before the rollout                                                                                                               |
| [`after/`](after/)                                     | The values Helm received, the rendered Kube Stack chart, the `OpenTelemetryCollector` and `Instrumentation` resources, the Collector ConfigMaps                                                                                                                                        |
| [`after/rendered/`](after/rendered/)                   | The branch's Deployments and StatefulSets, as applied                                                                                                                                                                                                                                  |
| [`after/cluster/`](after/cluster/)                     | The workloads, pods, and Secret names after the rollout, and `otel-env-by-pod.yaml`: the `OTEL_*` variables injected into each application                                                                                                                                             |
| [`diff/`](diff/)                                       | `source-changes.diff`; `branch-manifests-vs-cluster.diff` (empty: the cluster runs the branch); `rollback-manifests-vs-cluster.diff` (what a rollback re-applies); the Helm values against the reference values; the reference values of the guide against those of the install script |
| [`reference/`](reference/)                             | Datadog's reference `upstream/values.yaml` at `146dc86` and at `v0.1.1`, with their URLs                                                                                                                                                                                               |
| [`verify/verify-results.md`](verify/verify-results.md) | The checks after each rollout, and their results                                                                                                                                                                                                                                       |
| [`skill-findings.md`](skill-findings.md)               | The findings about the guide and the method                                                                                                                                                                                                                                            |
| [`capture.sh`](capture.sh)                             | Regenerates `before/` (except `runtime-state.md`), `after/`, `diff/`, and `reference/`, with read-only commands                                                                                                                                                                        |

Secrets: the files keep the names of the Kubernetes Secrets, never their content. The values of the variables and
ConfigMap keys whose name contains `KEY`, `TOKEN`, `PASSWORD`, or `SECRET` are replaced by `<redacted>`.

## Local deviations

These were applied to the cluster only, not to the repository:

- **carts image:** built from this branch with `minikube image build` and set with
  `--set image.repository=retail-store-sample-cart,image.tag=otel`, until a release includes the change. carts
  reports `version:otel`.
- **Deployments and StatefulSets only:** the rollout applied `helmfile template` output filtered to these kinds. The
  charts generate new database passwords on every render, which the running databases wouldn't accept.
- **Middleware restarts:** MySQL, PostgreSQL, RabbitMQ, Redis, and DynamoDB Local restarted to get their annotations
  and lost their `emptyDir` data. Each was rolled out before its application.
- **Install telemetry off:** `DD_INSTRUMENTATION_TELEMETRY_ENABLED=false`.

## Known issues of the environment

- orders can't publish to RabbitMQ: the `orders-rabbitmq` Secret of `main` has no username or password, and RabbitMQ
  refuses a blank login. Details in [`verify/verify-results.md`](verify/verify-results.md).
- ui logs an AWS SDK "Unable to load region" exception at startup, before and after the rollout.
- RabbitMQ restarted once at startup on its new `emptyDir` (`.erlang.cookie` `eacces`), then started.
