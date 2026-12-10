#!/usr/bin/env bash
# onprem/multihost/verify-node.sh - admission control and networking with machine 2.
#
# Run on machine 1 after add-node.sh. Needs the lab's demo data: deployment
# securepipe-app (its image is the pipeline-signed one), secret harbor-pull, and
# the images task3-unsigned:test and app:task3-repoint in Harbor.
#
#   1. signed image, pinned to machine 2, pulled fresh  -> ALLOWED, Running there,
#      and the kubelet event shows a real pull (Harbor reached through pfSense)
#   2. machine 1 -> that pod over the pod network       -> HTTP OK
#   3. unsigned image                                    -> DENIED, "no matching signatures"
#   4. tag repointed to another digest                   -> DENIED, "no matching signatures"
# 3 and 4 are decided by the API server's Kyverno webhook before scheduling, so
# they hold for every node, machine 2 included. They do not stop root on
# machine 2 from starting a container by hand (see docs/multihost.md, limits).
set -uo pipefail
K=${KUBECTL:-$HOME/.local/bin/kubectl}
NODE=${NODE_NAME:-sp-node-m2}
NS=securepipe-app
POLICY=verify-securepipe-images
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
  tolerations: [{key: securepipe.lab/machine, operator: Equal, value: m2, effect: NoSchedule}]
  imagePullSecrets: [{name: harbor-pull}]
  containers: [{name: app, image: "$2", imagePullPolicy: Always}]
YAML
}
$K -n $NS delete pod -l securepipe.lab/test=multihost --ignore-not-found --wait >/dev/null

echo "node: $($K get node "$NODE" -o jsonpath='{.metadata.name} {.status.addresses[0].address} Ready={.status.conditions[?(@.type=="Ready")].status} taints={.spec.taints[*].key}')"
if out=$(pod m2-signed "$signed" | $K apply -f - 2>&1) \
   && $K -n $NS wait pod/m2-signed --for=condition=Ready --timeout=300s >/dev/null 2>&1; then
    ok "signed ${signed%%@*}@…${signed: -12} -> ALLOWED, Running on $($K -n $NS get pod m2-signed -o jsonpath='{.spec.nodeName}')"
    pulled=$($K -n $NS get events --field-selector involvedObject.name=m2-signed,reason=Pulled -o jsonpath='{.items[*].message}')
    if grep -q 'Successfully pulled' <<<"$pulled"; then
        ok "image pulled from Harbor 192.168.10.40 through pfSense: ${pulled:0:110}"
    else
        ko "no fresh pull recorded (event: ${pulled:-none})"
    fi
else
    ko "signed image: $out $($K -n $NS get pod m2-signed -o jsonpath='{.status.containerStatuses[0].state}' 2>/dev/null)"
fi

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
    elif grep -q "$POLICY" <<<"$out" && grep -q "no matching signatures" <<<"$out"; then
        ok "$2 -> DENIED by $POLICY: no matching signatures"
    else
        ko "$2 rejected for another reason (missing image?): $(tr '\n' ' ' <<<"$out" | cut -c1-200)"
    fi
done
$K -n $NS delete pod -l securepipe.lab/test=multihost --ignore-not-found >/dev/null
echo "result: $pass PASS / $fail FAIL"
[ "$fail" = 0 ]
