#!/usr/bin/env bash
# onprem/multihost/verify-node.sh - prove admission control on the second machine.
#
#   1. signed image from the pipeline, pinned to machine 2  -> ALLOWED, Running there
#   2. unsigned image pushed by hand                        -> DENIED by Kyverno
#   3. tag repointed to another digest                      -> DENIED by Kyverno
# The signed image is the one the securepipe-app deployment runs now.
set -uo pipefail
K=${KUBECTL:-$HOME/.local/bin/kubectl}
NODE=${NODE_NAME:-sp-node-m2}
NS=securepipe-app
pass=0 fail=0
ok() { printf 'PASS  %s\n' "$*"; pass=$((pass+1)); }
ko() { printf 'FAIL  %s\n' "$*"; fail=$((fail+1)); }

signed=$($K -n $NS get deploy securepipe-app -o jsonpath='{.spec.template.spec.containers[0].image}')
pod() { # <name> <image>
    cat <<YAML
apiVersion: v1
kind: Pod
metadata: {name: $1, namespace: $NS, labels: {securepipe.lab/test: multihost}}
spec:
  nodeSelector: {kubernetes.io/hostname: $NODE}
  imagePullSecrets: [{name: harbor-pull}]
  containers: [{name: app, image: "$2"}]
YAML
}
$K -n $NS delete pod -l securepipe.lab/test=multihost --ignore-not-found --wait >/dev/null

echo "node: $($K get node "$NODE" -o jsonpath='{.metadata.name} {.status.addresses[0].address} Ready={.status.conditions[?(@.type=="Ready")].status}')"
if out=$(pod m2-signed "$signed" | $K apply -f - 2>&1) \
   && $K -n $NS wait pod/m2-signed --for=condition=Ready --timeout=300s >/dev/null 2>&1; then
    ok "signed $signed -> ALLOWED, Running on $($K -n $NS get pod m2-signed -o jsonpath='{.spec.nodeName}')"
else
    ko "signed image: $out $($K -n $NS get pod m2-signed -o jsonpath='{.status.containerStatuses[0].state}' 2>/dev/null)"
fi
# pod network across the two machines (flannel VXLAN inside VLAN 200)
pip=$($K -n $NS get pod m2-signed -o jsonpath='{.status.podIP}' 2>/dev/null)
if [ -n "$pip" ] && docker exec k3d-securepipe-server-0 wget -qO- -T5 "http://$pip:5000/" >/dev/null 2>&1; then
    ok "machine 1 -> pod $pip on machine 2: HTTP OK"
else
    ko "machine 1 cannot reach the pod on machine 2 (${pip:-no IP})"
fi
for t in "m2-unsigned harbor.lab.local/securepipe/task3-unsigned:test" \
         "m2-repointed harbor.lab.local/securepipe/app:task3-repoint"; do
    set -- $t
    if out=$(pod "$1" "$2" | $K apply -f - 2>&1); then
        ko "$2 was admitted"
    elif grep -q "verify-securepipe-images\|failed to verify\|no signatures\|admission webhook" <<<"$out"; then
        ok "$2 -> DENIED: $(grep -oE '(failed to verify[^.]*|no (matching )?signatures[^.]*|signature mismatch[^.]*)' <<<"$out" | head -1)"
    else
        ko "$2 rejected for another reason: $out"
    fi
done
$K -n $NS delete pod -l securepipe.lab/test=multihost --ignore-not-found >/dev/null
echo "result: $pass PASS / $fail FAIL"
[ "$fail" = 0 ]
