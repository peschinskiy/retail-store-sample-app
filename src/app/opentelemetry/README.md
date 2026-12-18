# OpenTelemetry to Datadog on minikube (upstream OpenTelemetry)

This folder deploys upstream OpenTelemetry to the minikube deployment of the retail store sample app, exporting
traces, metrics, and logs to Datadog's OTLP intake. It follows the upstream OpenTelemetry target of
[`ADAPT-EXISTING-CONFIG.md`](https://github.com/DataDog/opentelemetry-examples/blob/146dc86a9cb7d17b2c12e0be9d2ab32dbe09fe22/guides/kubernetes/configuration/opentelemetry-kube-stack/ddot/ADAPT-EXISTING-CONFIG.md)
at commit `146dc86`.

| Component                | What runs                                                                                                                                                                                                               |
| ------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| OpenTelemetry Collectors | `otel/opentelemetry-collector-contrib:0.166.0`: a `daemon` DaemonSet, which receives the OTLP of the applications and tails the pod logs, and a `cluster` Deployment. Both export to `https://otlp.<DD_SITE>`           |
| OpenTelemetry Operator   | Injects the OpenTelemetry configuration of the `Instrumentation` resource into the annotated pods                                                                                                                       |
| SDKs                     | The applications keep the SDK that their code starts: the Spring Boot starter (ui, carts, orders), the `NodeSDK` (checkout), and the OpenTelemetry SDK for Go (catalog). The `inject-sdk` annotation adds no second SDK |
| Datadog Agent            | None                                                                                                                                                                                                                    |

Files:

- [`values.minikube.yaml`](values.minikube.yaml): the overlay of the OpenTelemetry Kube Stack Helm chart, merged over
  the guide's `upstream/values.yaml` by the guide's `install` script.
- [`../templates/opentelemetry.yaml.gotmpl`](../templates/opentelemetry.yaml.gotmpl): the values of the application
  charts, active only when `OPENTELEMETRY_INSTRUMENTATION` is set. It annotates the pods with the `Instrumentation`
  and their `service.name`, `service.namespace`, and `datadog.log.source`.

The upstream target doesn't provide the following Datadog features: Database Monitoring correlation, Data Streams
Monitoring, Universal Service Monitoring, the Continuous Profiler, App and API Protection, Code Security, Live
Debugger, Dynamic Instrumentation, Feature Flags, Remote Configuration, Live Containers, Live Processes, Cloud Network
Monitoring, the Kubernetes events in Event Management, and the Orchestrator Explorer.

## 1. Install the OpenTelemetry components

The `install` script of the guide installs cert-manager, the OpenTelemetry Operator, the OpenTelemetry Collectors, and
the `datadog-secret` Secret, in the `opentelemetry-operator-system` namespace. Read it before running it. The script
doesn't read the files next to it: it downloads `upstream/values.yaml` from the tag of its `INSTALLER_VERSION`,
`v0.1.1`, whose values are the same as at commit `146dc86`, apart from comments. Take the script from that commit, which
has the same script as `v0.1.1`.

The script reads the Datadog API key from `DD_API_KEY`, and writes it only to the Secret. Set the variable from the
file that holds the key, in the same command, so that the key doesn't reach the shell history, a file, or the command
line. `$(...)` also removes a trailing newline of the file.

```sh
git clone https://github.com/DataDog/opentelemetry-examples.git
git -C opentelemetry-examples checkout 146dc86a9cb7d17b2c12e0be9d2ab32dbe09fe22
cd opentelemetry-examples/guides/kubernetes/configuration/opentelemetry-kube-stack

kubectl config use-context minikube
DD_API_KEY="$(cat ~/.ddog/.sandbox.key)" \
DD_INSTALL_FLOW=upstream \
DD_SITE=datadoghq.eu \
K8S_CLUSTER_NAME=<CLUSTER_NAME> \
DEPLOYMENT_ENVIRONMENT_NAME=<ENVIRONMENT> \
  ./install <path to this repository>/src/app/opentelemetry/values.minikube.yaml
```

- `<CLUSTER_NAME>`: `k8s.cluster.name`, dot-separated tokens of lowercase letters, digits, and `-`, at most 80
  characters. The Datadog hostname of the telemetry is `<node name>-<CLUSTER_NAME>`.
- `<ENVIRONMENT>`: `deployment.environment.name`, the `env` tag in Datadog.
- The script reports its completion to Datadog's instrumentation telemetry intake, with the API key. Add
  `DD_INSTRUMENTATION_TELEMETRY_ENABLED=false` to turn this off.
- The script fails when the OpenTelemetry Operator's CRDs already exist from an installation it didn't make.
- Running the script again reverts the changes made to the installation by other means: pass the overlay every time.

Wait for the OpenTelemetry Collectors, which the OpenTelemetry Operator creates after the script returns:

```sh
kubectl rollout status daemonset/opentelemetry-kube-stack-daemon-collector --namespace opentelemetry-operator-system
kubectl rollout status deployment/opentelemetry-kube-stack-cluster-collector --namespace opentelemetry-operator-system
```

Check that the OTLP endpoint answers from the namespace of the applications. Any HTTP status code proves that it's
reachable; `000` means that it isn't:

```sh
kubectl run otlp-check --restart=Never --namespace default --image=curlimages/curl --command -- \
  curl -s -o /dev/null -w '%{http_code}\n' -X POST -H 'Content-Type: application/json' -d '{}' \
  http://opentelemetry-kube-stack-daemon-collector.opentelemetry-operator-system.svc.cluster.local:4318/v1/traces
kubectl wait pod/otlp-check --namespace default --for=jsonpath='{.status.phase}'=Succeeded --timeout=60s
kubectl logs otlp-check --namespace default
kubectl delete pod otlp-check --namespace default
```

## 2. Annotate the applications

Render the charts with `OPENTELEMETRY_INSTRUMENTATION`, one release at a time, and apply only their Deployments and
StatefulSets:

```sh
export OPENTELEMETRY_INSTRUMENTATION=opentelemetry-operator-system/opentelemetry-kube-stack
helmfile template -f src/app/helmfile.yaml --skip-tests -q -l name=<release> \
  | yq 'select(.kind == "Deployment" or .kind == "StatefulSet")' \
  | kubectl apply -f -
```

- Don't apply the Secrets: `helmfile template` can't read the cluster, so the charts generate new database
  passwords on every render, which the running databases don't accept.
- The middleware pods (MySQL, PostgreSQL, RabbitMQ, Redis, DynamoDB Local) restart to get their annotations, and lose
  their data, which is in `emptyDir` volumes. Roll out a release's middleware before its application, and restart the
  application afterwards, so that it creates its tables and queues again.
- The OpenTelemetry Operator only configures the pods created after the annotation: check that the new pods have the
  `OTEL_*` variables, for example with `kubectl get pod <pod> -o jsonpath='{.spec.containers[0].env}'`.

## Images

The 1.6.3 images work with this configuration, but the carts image doesn't trace its DynamoDB calls: the AWS SDK
instrumentation reads `GlobalOpenTelemetry`, which the Spring Boot starter doesn't register. The
`OpenTelemetryGlobalConfiguration` classes of ui, carts, and orders register it. Until an image with this change is
released, build carts into minikube and override its image for the `carts` release:

```sh
# Run from src/cart: with a directory argument, minikube doesn't find the Dockerfile and still exits 0.
(cd src/cart && minikube image build -t retail-store-sample-cart:otel -f Dockerfile .)
helmfile template -f src/app/helmfile.yaml --skip-tests -q -l name=carts \
  --set image.repository=retail-store-sample-cart,image.tag=otel \
  | yq 'select(.kind == "Deployment" or .kind == "StatefulSet")' \
  | kubectl apply -f -
```

## Rollback

Roll back the applications first, then the OpenTelemetry components.

1. Render the charts without `OPENTELEMETRY_INSTRUMENTATION`, one release at a time, and apply their Deployments and
   StatefulSets, with the same precautions as in step 2: the middleware restarts and loses its data. The new pods
   have no `OTEL_*` variable, so the SDKs go back to their defaults: off in ui, carts, and orders, not started in
   catalog, and exporting nowhere in checkout.

   ```sh
   unset OPENTELEMETRY_INSTRUMENTATION
   helmfile template -f src/app/helmfile.yaml --skip-tests -q -l name=<release> \
     | yq 'select(.kind == "Deployment" or .kind == "StatefulSet")' \
     | kubectl apply -f -
   ```

   To roll back the repository too, revert the migration commits. carts goes back to the released image when it's
   rendered without the `--set image...` override.

2. Uninstall the OpenTelemetry components:

   ```sh
   helm uninstall opentelemetry-kube-stack -n opentelemetry-operator-system
   kubectl delete secret datadog-secret -n opentelemetry-operator-system
   helm uninstall cert-manager -n cert-manager # only if nothing else uses it
   ```

   Helm keeps the CRDs of the OpenTelemetry Operator and cert-manager. The guide's
   [`uninstall`](https://github.com/DataDog/opentelemetry-examples/blob/146dc86a9cb7d17b2c12e0be9d2ab32dbe09fe22/guides/kubernetes/configuration/opentelemetry-kube-stack/uninstall)
   script also deletes them, and their custom resources: use it only on a cluster dedicated to this deployment.
