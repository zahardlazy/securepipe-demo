#!/usr/bin/env bash
# A pod in securepipe-app that must contact Harbor (pull Always) becomes Ready
# using only what the namespace itself provides.
set -uo pipefail
k() { "$HOME/.local/bin/kubectl" -n securepipe-app "$@"; }
image=$(k get deploy securepipe-app -o jsonpath='{.spec.template.spec.containers[0].image}')
trap 'k delete pod pull-check --wait=false >/dev/null 2>&1' EXIT
k delete pod pull-check --ignore-not-found --wait=true >/dev/null 2>&1
k apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: pull-check}
spec:
  nodeName: k3d-securepipe-agent-2-0
  containers:
    - {name: app, image: "$image", imagePullPolicy: Always,
       resources: {requests: {cpu: 50m, memory: 64Mi}, limits: {cpu: 200m, memory: 128Mi}}}
YAML
if k wait pod/pull-check --for=condition=Ready --timeout=120s >/dev/null 2>&1; then
    echo "PASS: securepipe-app pulls its image from the private Harbor project"
else
    echo "FAIL: securepipe-app cannot pull its image"
    k get events --field-selector involvedObject.name=pull-check -o custom-columns=R:.reason,M:.message | tail -3 | cut -c1-250
    exit 1
fi
