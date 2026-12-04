#!/usr/bin/env bash
# onprem/tests/test_vlan_services.sh - real services answer over the VLANs, and
# only along the flows pfSense allows. Needs root and vlan-services.sh up.
set -uo pipefail
cd "$(dirname "$0")/../.."
[ "$(id -u)" = 0 ] || { echo "SKIP: VLAN service test needs root"; exit 0; }
ip link show sp-t-vault >/dev/null 2>&1 || { echo "SKIP: services are not attached (onprem/pfsense/vlan-services.sh up)"; exit 0; }
CA=/home/starfall/lab-certs/lab-rootCA.pem
fail=0
from() { # <dev|container> cmd...
    local src=$1; shift
    if [ "$src" = dev ]; then ip netns exec sp-dev "$@"
    else nsenter -t "$(docker inspect -f '{{.State.Pid}}' "$src")" -n "$@"; fi
}
http() { # <src> <expected-code-regex> <host> <ip> <port> <scheme> <path>
    local code
    code=$(from "$1" curl -s -o /dev/null -w '%{http_code}' -m 8 --cacert "$CA" \
        --resolve "$3:$5:$4" "$6://$3:$5$7")
    if [[ $code =~ ^($2)$ ]]; then echo "PASS: $1 -> $4:$5$7 HTTP $code"
    else echo "FAIL: $1 -> $4:$5$7 HTTP $code (want $2)"; fail=1; fi
}
tcp() { # <src> open|blocked <ip> <port>
    local got=blocked
    from "$1" timeout 4 bash -c "exec 3<>/dev/tcp/$3/$4" 2>/dev/null && got=open
    if [ "$got" = "$2" ]; then echo "PASS: $1 -> $3:$4 $got"
    else echo "FAIL: $1 -> $3:$4 is $got, want $2"; fail=1; fi
}
echo "--- developer (VLAN 10) ---"
http dev '200' gitlab.lab.local 192.168.10.10 443 https /users/sign_in
tcp dev open 192.168.10.10 22
tcp dev blocked 192.168.10.20 8200
tcp dev blocked 192.168.10.40 443
tcp dev blocked 192.168.20.100 6443
echo "--- CI runner (VLAN 100) ---"
http gitlab-runner '200' vault.lab.local 192.168.10.20 8200 http /v1/sys/health
http gitlab-runner '200' sonarqube.lab.local 192.168.10.30 9000 http /api/system/status
http gitlab-runner '200|302' defectdojo.lab.local 192.168.10.30 8080 http /login
http gitlab-runner '200' harbor.lab.local 192.168.10.40 443 https /api/v2.0/health
tcp gitlab-runner open 192.168.20.100 6443
tcp gitlab-runner blocked 192.168.20.100 10250
tcp gitlab open 192.168.20.100 6443
echo "--- CI job container (Docker lab network -> forwarder -> VLANs) ---"
runner_ip=$(docker inspect -f '{{(index .NetworkSettings.Networks "lab").IPAddress}}' gitlab-runner)
if docker exec gitlab-runner grep -q "k3d-securepipe-serverlb:$runner_ip\"] # sp-vlan" /etc/gitlab-runner/config.toml; then
    echo "PASS: job containers resolve Harbor and the K3s API to the forwarder"
else echo "FAIL: runner config has no current sp-vlan extra_hosts"; fail=1; fi
k3s_before=$(cat /sys/class/net/sp-t-k3s/statistics/tx_bytes)
for u in harbor.lab.local/api/v2.0/health k3d-securepipe-serverlb:6443/version; do
    code=$(docker run --rm --network lab --add-host "harbor.lab.local:$runner_ip" \
        --add-host "k3d-securepipe-serverlb:$runner_ip" --entrypoint curl nginx:stable-alpine \
        -sk -o /dev/null -w '%{http_code}' -m 8 "https://$u")
    if [[ $code =~ ^(200|401)$ ]]; then echo "PASS: job container -> $u HTTP $code"
    else echo "FAIL: job container -> $u HTTP $code"; fail=1; fi
done
k3s_after=$(cat /sys/class/net/sp-t-k3s/statistics/tx_bytes)
if [ $((k3s_after - k3s_before)) -gt 500 ] && docker logs --since 60s sp-front-ci 2>/dev/null | grep -q -- '-> 192.168.20.100:6443'; then
    echo "PASS: that K3s call crossed into VLAN 200 ($((k3s_after - k3s_before)) bytes)"
else echo "FAIL: K3s call did not use the VLAN path"; fail=1; fi
echo "--- production (VLAN 200) ---"
for n in k3d-securepipe-server-0 k3d-securepipe-agent-1-0 k3d-securepipe-agent-2-0 k3d-securepipe-agent-3-0; do
    http "$n" '200' harbor.lab.local 192.168.10.40 443 https /api/v2.0/health
    tcp "$n" blocked 192.168.10.20 8200
done
tcp k3d-securepipe-server-0 blocked 192.168.10.10 22
echo "--- kubelet image pull ---"
# A throwaway namespace gets a copy of the robot pull secret (never printed) and a
# pod that must pull from Harbor on one worker; its bytes cross sp-t-harbor.
k() { runuser -u starfall -- /home/starfall/.local/bin/kubectl "$@"; }
ns=sp-vlan-pull node=k3d-securepipe-agent-1-0
trap 'k delete ns "$ns" --wait=false >/dev/null 2>&1' EXIT
image=$(k -n securepipe-app get deploy securepipe-app -o jsonpath='{.spec.template.spec.containers[0].image}')
k create ns "$ns" >/dev/null
k -n kyverno get secret kyverno-harbor-robot -o json | python3 -c '
import json, sys
s = json.load(sys.stdin)
s["metadata"] = {"name": "pull", "namespace": sys.argv[1]}
json.dump(s, sys.stdout)' "$ns" | k apply -f - >/dev/null
before=$(cat /sys/class/net/sp-t-harbor/statistics/tx_bytes)
k apply -f - >/dev/null <<YAML
apiVersion: v1
kind: Pod
metadata: {name: pull, namespace: $ns}
spec:
  nodeName: $node
  imagePullSecrets: [{name: pull}]
  containers: [{name: app, image: "$image", imagePullPolicy: Always}]
YAML
if k -n "$ns" wait pod/pull --for=condition=Ready --timeout=120s >/dev/null 2>&1; then ready=1; else ready=0; fi
after=$(cat /sys/class/net/sp-t-harbor/statistics/tx_bytes)
resolved=$(docker exec "$node" sh -c 'grep "# sp-vlan" /etc/hosts' | awk '{print $1}')
if [ "$ready" = 1 ] && [ "$resolved" = 192.168.10.40 ] && [ $((after - before)) -gt 1000 ]; then
    echo "PASS: $node pulled the signed app image from Harbor across VLAN 200 -> 100 ($((after - before)) bytes into the Harbor port)"
else
    echo "FAIL: pull ready=$ready resolved=$resolved bytes=$((after - before))"
    k -n "$ns" get events -o custom-columns=R:.reason,M:.message | tail -4 | cut -c1-250; fail=1
fi
exit "$fail"
