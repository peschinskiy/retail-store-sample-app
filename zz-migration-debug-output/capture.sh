#!/usr/bin/env bash
# Regenerates the captures of zz-migration-debug-output/ from the minikube cluster and the repository.
# Read-only: kubectl get, kubectl diff, kubectl apply --dry-run=server, helm get, helmfile template, git.
# Keeps README.md and the hand-written reports (*.md at the top, verify/, before/cluster/runtime-state.md).
#
# Usage, from the repository root, with the kubectl context on the minikube cluster:
#   BASE=<commit before the migration> zz-migration-debug-output/capture.sh
set -euo pipefail

OUT="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(git -C "$OUT" rev-parse --show-toplevel)"
BASE="${BASE:-main}"
# shellcheck source=env.sh
source "$OUT/env.sh"

APPS=(catalog carts orders checkout ui)
APP_NS=default
OTEL_NS=opentelemetry-operator-system
GUIDE_RAW="https://raw.githubusercontent.com/DataDog/opentelemetry-examples"
GUIDE_PATH="guides/kubernetes/configuration/opentelemetry-kube-stack"

# Delete the previous captures, but keep the README and the hand-written reports.
find "$OUT/before" "$OUT/after" "$OUT/diff" "$OUT/reference" -mindepth 1 \
  ! -name runtime-state.md -delete 2>/dev/null || true
mkdir -p "$OUT"/{before/cluster,before/repo-rendered,after/cluster,after/rendered,diff,reference}

# Redaction: drop managedFields and last-applied-configuration (which repeats the env), redact the values of the
# variables and ConfigMap keys whose name contains KEY, TOKEN, PASSWORD or SECRET, and never keep a Secret, only its
# name. The comparisons run on unredacted renders in a temporary directory; only redacted files are written to $OUT.
redact() {
  yq '
    del(.. | select(type == "!!map" and has("managedFields")).managedFields) |
    del(.. | select(type == "!!map" and has("kubectl.kubernetes.io/last-applied-configuration"))."kubectl.kubernetes.io/last-applied-configuration") |
    (.. | select(type == "!!map" and has("name") and has("value") and (.name | test("KEY|TOKEN|PASSWORD|SECRET"))).value) = "<redacted>" |
    (.. | select(type == "!!map") | .[] | select(tag == "!!str" and (key | test("KEY|TOKEN|PASSWORD|SECRET")))) = "<redacted>" |
    del(.items[]? | select(.kind == "Secret"))
  '
}
# The same for text (diffs): "NAME_KEY: value" lines, and the "value:" line after "name: NAME_KEY".
redact_text() {
  awk '
    /\{"apiVersion":/ { sub(/\{"apiVersion":.*/, "<last-applied-configuration omitted: it repeats the manifest>"); print; next }
    hide && /value:/ { sub(/value:.*/, "value: <redacted>"); hide = 0; print; next }
    { hide = ($0 ~ /name: [A-Za-z0-9_]*(KEY|TOKEN|PASSWORD|SECRET)/) }
    /(KEY|TOKEN|PASSWORD|SECRET)[A-Za-z0-9_]*: [^ ]/ && !/secretKeyRef|key: / { sub(/: .*/, ": <redacted>") }
    { print }
  '
}
no_secrets() { yq 'select(.kind != "Secret" and .kind != null)'; }
secret_names() { yq -N 'select(.kind == "Secret") | .metadata.name'; }

render() { # render <dir with src/app> <release> [helmfile args...]
  local dir=$1 release=$2
  shift 2
  helmfile template -f "$dir/src/app/helmfile.yaml" --skip-tests -q -l "name=$release" "$@"
}

# --- before/cluster: the revisions kept from before the rollout (pods and their env are gone) --------------------
for d in $(kubectl get deploy -n "$APP_NS" -o name | cut -d/ -f2); do
  kubectl get rs -n "$APP_NS" -o yaml |
    yq ".items[] | select(.metadata.ownerReferences[0].name == \"$d\" and .metadata.annotations.\"deployment.kubernetes.io/revision\" == \"1\")" |
    redact >"$OUT/before/cluster/replicaset-$d-revision-1.yaml"
done
for s in $(kubectl get sts -n "$APP_NS" -o name | cut -d/ -f2); do
  kubectl get controllerrevisions -n "$APP_NS" -o yaml |
    yq ".items[] | select(.metadata.ownerReferences[0].name == \"$s\" and .revision == 1)" |
    redact >"$OUT/before/cluster/controllerrevision-$s-revision-1.yaml"
done

# --- before/repo-rendered: the base branch, rendered as it was applied (helmfile template | kubectl apply) --------
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BASE_DIR="$TMP/base"
RAW="$TMP/raw"
mkdir -p "$BASE_DIR" "$RAW/before" "$RAW/after"
git -C "$ROOT" archive "$BASE" src | tar -x -C "$BASE_DIR"
git -C "$ROOT" rev-parse "$BASE" >"$OUT/before/repo-rendered/base-commit.txt"
for r in "${APPS[@]}"; do
  rendered="$(OPENTELEMETRY_INSTRUMENTATION='' render "$BASE_DIR" "$r")"
  echo "$rendered" | no_secrets >"$RAW/before/$r.yaml"
  redact <"$RAW/before/$r.yaml" >"$OUT/before/repo-rendered/$r.yaml"
  echo "$rendered" | secret_names >>"$OUT/before/repo-rendered/secret-names.txt"
done
# Proof that the base branch reproduces the cluster before the rollout: the pod templates of the server-side dry run
# of the base manifests, against the pod templates of revision 1.
{
  echo "# Pod templates: base branch (server-side dry run) against revision 1 in the cluster. Empty diff = identical."
  for f in "$OUT"/before/cluster/*.yaml; do
    kind=$(yq '.kind' "$f")
    name=$(yq '.metadata.ownerReferences[0].name' "$f")
    release=${name%%-*}
    if [[ $kind == ControllerRevision ]]; then
      cluster_tpl=$(yq '.data.spec.template.spec' "$f")
    else
      cluster_tpl=$(yq '.spec.template.spec' "$f")
    fi
    repo_tpl=$(yq "select(.metadata.name == \"$name\" and (.kind == \"Deployment\" or .kind == \"StatefulSet\"))" "$RAW/before/$release.yaml" |
      kubectl apply --dry-run=server -o yaml -f - | yq '.spec.template.spec' | redact)
    echo "## $name"
    diff <(echo "$repo_tpl") <(echo "$cluster_tpl") || true
  done
} >"$OUT/before/repo-rendered/diff-against-cluster.txt"

# --- after/rendered: the branch, rendered with the Instrumentation (carts with the locally built image) ------------
for r in "${APPS[@]}"; do
  args=()
  [[ $r == carts ]] && args=(--set "image.repository=$CARTS_IMAGE_REPOSITORY,image.tag=$CARTS_IMAGE_TAG")
  render "$ROOT" "$r" ${args[@]+"${args[@]}"} | yq 'select(.kind == "Deployment" or .kind == "StatefulSet")' \
    >"$RAW/after/$r.yaml"
  redact <"$RAW/after/$r.yaml" >"$OUT/after/rendered/$r.yaml"
done

# --- after: the OpenTelemetry Kube Stack release ------------------------------------------------------------------
helm list -A -o yaml >"$OUT/after/helm-releases.yaml"
helm get values -n "$OTEL_NS" opentelemetry-kube-stack -o yaml | redact >"$OUT/after/kube-stack-values.yaml"
helm get manifest -n "$OTEL_NS" opentelemetry-kube-stack | no_secrets | redact >"$OUT/after/kube-stack-manifest.yaml"
kubectl get opentelemetrycollectors,instrumentations -n "$OTEL_NS" -o yaml | redact >"$OUT/after/otel-custom-resources.yaml"
kubectl get configmap -n "$OTEL_NS" -l app.kubernetes.io/managed-by=opentelemetry-operator -o yaml |
  redact >"$OUT/after/collector-configmaps.yaml"

# --- after/cluster: the cluster after the rollout -----------------------------------------------------------------
for ns in "$APP_NS" "$OTEL_NS"; do
  kubectl get deploy,sts,ds,svc,configmap -n "$ns" -o yaml | redact >"$OUT/after/cluster/$ns-workloads.yaml"
  kubectl get pods -n "$ns" -o yaml | redact >"$OUT/after/cluster/$ns-pods.yaml"
  kubectl get secrets -n "$ns" -o name >"$OUT/after/cluster/$ns-secret-names.txt"
done
kubectl get pods -A -o wide >"$OUT/after/cluster/pods.txt"
# Effective OTEL_* environment of each application container, as injected by the OpenTelemetry Operator.
kubectl get pods -n "$APP_NS" -o yaml | yq -P '
  [.items[] | {"pod": .metadata.name, "env": ([.spec.containers[0].env[]? | select(.name | test("^OTEL_"))] | map({(.name): (.value // .valueFrom)}) )}]
' >"$OUT/after/cluster/otel-env-by-pod.yaml"

# --- diff ---------------------------------------------------------------------------------------------------------
git -C "$ROOT" diff "$BASE" HEAD -- . ':!zz-migration-debug-output' ':!.gitattributes' >"$OUT/diff/source-changes.diff"
# The branch's manifests against the cluster: an empty diff means the cluster runs the branch.
for r in "${APPS[@]}"; do
  echo "## $r"
  kubectl diff -f "$RAW/after/$r.yaml" || true
done | redact_text >"$OUT/diff/branch-manifests-vs-cluster.diff"
# The base branch's manifests against the cluster: what a rollback re-applies.
for r in "${APPS[@]}"; do
  echo "## $r"
  yq 'select(.kind == "Deployment" or .kind == "StatefulSet")' "$RAW/before/$r.yaml" |
    kubectl diff -f - || true
done | redact_text >"$OUT/diff/rollback-manifests-vs-cluster.diff"

# --- reference: Datadog's reference values -----------------------------------------------------------------------
for rev in "$GUIDE_REVISION" "$INSTALLER_VERSION"; do
  curl --proto '=https' --tlsv1.2 -fsSL -o "$OUT/reference/upstream-values-$rev.yaml" \
    "$GUIDE_RAW/$rev/$GUIDE_PATH/upstream/values.yaml"
done
{
  echo "upstream-values-$GUIDE_REVISION.yaml: $GUIDE_RAW/$GUIDE_REVISION/$GUIDE_PATH/upstream/values.yaml"
  echo "upstream-values-$INSTALLER_VERSION.yaml: $GUIDE_RAW/$INSTALLER_VERSION/$GUIDE_PATH/upstream/values.yaml"
  echo "The install script $INSTALLER_VERSION downloads the second one."
} >"$OUT/reference/SOURCES.txt"
diff -u "$OUT/reference/upstream-values-$GUIDE_REVISION.yaml" "$OUT/reference/upstream-values-$INSTALLER_VERSION.yaml" \
  >"$OUT/diff/reference-values-guide-vs-installer.diff" || true
# The values Helm received (reference + overlay + the script's --set) against the reference values.
diff -u <(yq -P '... comments="" | sort_keys(..)' "$OUT/reference/upstream-values-$INSTALLER_VERSION.yaml") \
  <(yq -P '... comments="" | sort_keys(..)' "$OUT/after/kube-stack-values.yaml") >"$OUT/diff/kube-stack-values-vs-reference.diff" || true

# Last check: no value that looks like a Datadog API key (32 hex characters; commit hashes have 40).
if grep -rIlE '\b[0-9a-f]{32}\b' "$OUT" --exclude=capture.sh; then
  echo "WARNING: the files above contain strings that look like keys; check them before committing." >&2
  exit 1
fi
echo "Captured into $OUT"
