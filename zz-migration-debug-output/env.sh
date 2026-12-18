# Variables of the dry run: the install, the rendering of the application manifests, and the pinned versions.
# No secret here: the install read the Datadog API key from a local file into the datadog-secret Kubernetes Secret.

# Guide and install script
export GUIDE_REVISION=146dc86a9cb7d17b2c12e0be9d2ab32dbe09fe22
export INSTALLER_VERSION=v0.1.1
export DD_INSTALL_FLOW=upstream
export DD_SITE=datadoghq.eu
export K8S_CLUSTER_NAME=retail-store-minikube
export DEPLOYMENT_ENVIRONMENT_NAME=sandbox
export DD_INSTRUMENTATION_TELEMETRY_ENABLED=false

# Application charts (src/app/templates/opentelemetry.yaml.gotmpl)
export OPENTELEMETRY_INSTRUMENTATION=opentelemetry-operator-system/opentelemetry-kube-stack
# carts runs an image built into minikube from this branch (src/app/opentelemetry/README.md, "Images")
export CARTS_IMAGE_REPOSITORY=retail-store-sample-cart
export CARTS_IMAGE_TAG=otel

# Versions
export MINIKUBE_VERSION=v1.39.0
export KUBERNETES_VERSION=v1.37
export CERT_MANAGER_VERSION=v1.21.3
export KUBE_STACK_CHART_VERSION=0.29.0
export OTEL_OPERATOR_VERSION=0.162.0
export OTEL_COLLECTOR_IMAGE=otel/opentelemetry-collector-contrib:0.166.0
export APP_VERSION=1.6.3
export SPRING_BOOT_STARTER_VERSION=2.17.0
export HELM_VERSION=v4.3.3
export HELMFILE_VERSION=v1.8.7
