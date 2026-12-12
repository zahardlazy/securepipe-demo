#!/usr/bin/env bash
# Task 2: Kyverno lab-CA trust + Harbor robot credentials + ClusterPolicies.
# Harbor robot creds are read from Vault KV kv/data/ci/harbor at runtime and
# never printed. Idempotent.
set -euo pipefail
cd "$(dirname "$0")/../.."
CA="$HOME/lab-certs/lab-rootCA.pem"
VT=$(cat ~/secrets/vault-root-token)

echo "--- 1. CA configmap for the kyverno controllers ---"
kubectl -n kyverno create configmap kyverno-lab-ca \
  --from-file=lab-rootCA.pem="$HOME/lab-certs/lab-rootCA.pem" \
  --dry-run=client -o yaml | kubectl apply -f -

echo "--- 2. patch controllers: mount CA + SSL_CERT_DIR ---"
for DEP in kyverno-admission-controller kyverno-background-controller kyverno-reports-controller; do
  CN=$(kubectl -n kyverno get deploy "$DEP" -o jsonpath='{.spec.template.spec.containers[0].name}')
  cat > /tmp/kyv-patch.yaml <<EOP
spec:
  template:
    spec:
      containers:
        - name: "$CN"
          volumeMounts:
            - name: lab-ca
              mountPath: /etc/ssl/certs/kyverno-lab
              readOnly: true
          env:
            - name: SSL_CERT_DIR
              value: /etc/ssl/certs:/etc/ssl/certs/kyverno-lab
      volumes:
        - name: lab-ca
          configMap:
            name: kyverno-lab-ca
EOP
  kubectl -n kyverno patch deployment "$DEP" --patch-file /tmp/kyv-patch.yaml
  kubectl -n kyverno rollout status deployment "$DEP" --timeout=180s
done
rm -f /tmp/kyv-patch.yaml
# at its default 128Mi limit the reports controller kept thrashing and slowed the whole host (RUNLOG)
kubectl -n kyverno set resources deployment/kyverno-reports-controller --limits=memory=768Mi
kubectl -n kyverno rollout status deployment/kyverno-reports-controller --timeout=180s

echo "--- 3. Harbor robot secret for signature reads ---"
curl -sS --cacert "$CA" -H "X-Vault-Token: $VT" https://vault.lab.local/v1/kv/data/ci/harbor > /tmp/kv.json
RU=$(python3 -c 'import json;print(json.load(open("/tmp/kv.json"))["data"]["data"]["robot_user"])')
RP=$(python3 -c 'import json;print(json.load(open("/tmp/kv.json"))["data"]["data"]["robot_secret"])')
rm -f /tmp/kv.json
mkdir -p /tmp/kyv-dockercfg
printf '{"auths":{"harbor.lab.local":{"auth":"%s"}}}' "$(printf '%s:%s' "$RU" "$RP" | base64 | tr -d '\n')" > /tmp/kyv-dockercfg/.dockerconfigjson
kubectl -n kyverno create secret generic kyverno-harbor-robot \
  --type kubernetes.io/dockerconfigjson \
  --from-file=.dockerconfigjson=/tmp/kyv-dockercfg/.dockerconfigjson \
  --dry-run=client -o yaml | kubectl apply -f -
rm -rf /tmp/kyv-dockercfg
echo "secret kyverno-harbor-robot applied (values not printed)"

echo "--- 4. apply ClusterPolicies ---"
kubectl apply -f onprem/k8s/verify-securepipe-images.yaml
kubectl apply -f onprem/k8s/restrict-image-registries-securepipe-app.yaml
kubectl get clusterpolicies.kyverno.io
echo "TASK2-SETUP-DONE"
