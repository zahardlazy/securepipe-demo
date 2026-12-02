#!/usr/bin/env bash
# onprem/scripts/task2-gui-install.sh - install Headlamp + Kyverno Policy Reporter UI
# into the k3d cluster, with RBAC: Headlamp edits namespace securepipe-app and
# reads the rest of the cluster. Images pinned by tag AND by digest (set via
# kubectl patch after the helm install: charts do not support image digests).
# Requires: helm 3.16.4 at ~/.local/bin (installed with sha256 verified tarball),
# kubectl 1.35.10, the k3d cluster securepipe running.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

HELM_VERSION=3.16.4
HEADLAMP_CHART=0.46.0
HEADLAMP_TAG=v0.46.0
HEADLAMP_DIGEST=sha256:8a0ef97527544baa2b35825940ddf4db6e2d09c30cd5aa31fd269ff604cc8b75
PR_CHART=3.11.2
PR_TAG=3.11.2
PR_DIGEST=sha256:2b33409d34be3195f16d9ed2c89f8b58001aeec986b254ba6bb45323d6d1e884
PRUI_TAG=2.9.1
PRUI_DIGEST=sha256:642762427ef5bc941b22f51f6e7c5c8f116a0635132239d11fc89826edbd3eaf

helm version | grep -q "v${HELM_VERSION}" || { echo "ERROR: helm ${HELM_VERSION} required (see onprem/docs/PROGRESS.md)" >&2; exit 1; }
kubectl get node k3d-securepipe-server-0 >/dev/null 2>&1 || { echo "ERROR: k3d cluster not reachable" >&2; exit 1; }

helm repo add headlamp https://kubernetes-sigs.github.io/headlamp/ --force-update >/dev/null
helm repo add policy-reporter https://kyverno.github.io/policy-reporter --force-update >/dev/null
timeout 90 helm repo update >/dev/null

# --- Headlamp (namespace headlamp) ---
helm upgrade --install headlamp headlamp/headlamp \
    --version "${HEADLAMP_CHART}" \
    --namespace headlamp --create-namespace \
    --set image.tag="${HEADLAMP_TAG}" \
    --set serviceAccount.create=true \
    --set serviceAccount.name=headlamp-sa \
    >/dev/null

# --- RBAC: edit securepipe-app, read the rest ---
kubectl apply -f - <<'RBAC'
apiVersion: v1
kind: ServiceAccount
metadata:
  name: headlamp-sa
  namespace: headlamp
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata:
  name: securepipe-readonly
rules:
  - apiGroups: [""]
    resources: ["pods", "pods/log", "services", "endpoints", "configmaps",
                "persistentvolumeclaims", "namespaces", "nodes", "events", "persistentvolumes"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["apps"]
    resources: ["deployments", "replicasets", "statefulsets", "daemonsets"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["batch"]
    resources: ["jobs", "cronjobs"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["autoscaling"]
    resources: ["horizontalpodautoscalers"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["networking.k8s.io"]
    resources: ["ingresses", "networkpolicies"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["rbac.authorization.k8s.io"]
    resources: ["clusterroles", "clusterrolebindings", "roles", "rolebindings"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["apiextensions.k8s.io"]
    resources: ["customresourcedefinitions"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["kyverno.io"]
    resources: ["clusterpolicies", "policies", "policyexceptions", "clusterpolicyexceptions"]
    verbs: ["get", "list", "watch"]
  - apiGroups: ["wgpolicyk8s.io"]
    resources: ["policyreports", "clusterpolicyreports"]
    verbs: ["get", "list", "watch"]
  - nonResourceURLs: ["*"]
    verbs: ["get"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: headlamp-readonly
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: securepipe-readonly
subjects:
  - kind: ServiceAccount
    name: headlamp-sa
    namespace: headlamp
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: securepipe-app-edit
  namespace: securepipe-app
rules:
  - apiGroups: ["", "apps", "batch"]
    resources: ["pods", "pods/log", "pods/exec", "pods/portforward", "services", "endpoints",
                "deployments", "replicasets", "statefulsets", "daemonsets", "jobs", "cronjobs",
                "configmaps", "persistentvolumeclaims"]
    verbs: ["get", "list", "watch", "create", "update", "patch", "delete"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: headlamp-edit
  namespace: securepipe-app
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: securepipe-app-edit
subjects:
  - kind: ServiceAccount
    name: headlamp-sa
    namespace: headlamp
RBAC

# --- Policy Reporter + UI (namespace policy-reporter) ---
helm upgrade --install policy-reporter policy-reporter/policy-reporter \
    --version "${PR_CHART}" \
    --namespace policy-reporter --create-namespace \
    --set image.tag="${PR_TAG}" \
    --set ui.enabled=true \
    --set ui.image.tag="${PRUI_TAG}" \
    --set kyvernoPlugin.enabled=false \
    --set metrics.enabled=false \
    >/dev/null

# --- pin images by digest (charts only support tags) ---
kubectl -n headlamp set image deployment/headlamp headlamp="ghcr.io/headlamp-k8s/headlamp@${HEADLAMP_DIGEST}" >/dev/null
kubectl -n policy-reporter set image deployment/policy-reporter policy-reporter="ghcr.io/kyverno/policy-reporter@${PR_DIGEST}" >/dev/null
kubectl -n policy-reporter set image deployment/policy-reporter-ui policy-reporter-ui="ghcr.io/kyverno/policy-reporter-ui@${PRUI_DIGEST}" >/dev/null

# --- static SA token for Headlamp login -> ~/secrets (never printed) ---
if ! kubectl -n headlamp get secret headlamp-token >/dev/null 2>&1; then
    kubectl apply -f - <<'TOKSEC'
apiVersion: v1
kind: Secret
metadata:
  name: headlamp-token
  namespace: headlamp
  annotations:
    kubernetes.io/service-account.name: headlamp-sa
type: kubernetes.io/service-account-token
TOKSEC
fi
kubectl -n headlamp get secret headlamp-token -o jsonpath='{.data.token}' | base64 -d > "$HOME/secrets/headlamp-token"
chmod 600 "$HOME/secrets/headlamp-token"

# --- wait for rollouts ---
kubectl -n headlamp rollout status deployment/headlamp --timeout=180s
kubectl -n policy-reporter rollout status deployment/policy-reporter --timeout=180s
kubectl -n policy-reporter rollout status deployment/policy-reporter-ui --timeout=180s

echo "GUI installed: headlamp/headlamp-sa (edit securepipe-app, read cluster),"
echo "policy-reporter + ui (digest-pinned). Token file: ~/secrets/headlamp-token (600)."
