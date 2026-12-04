#!/usr/bin/env bash
# onprem/demo/reset-demo.sh - return the lab to the pre-demo state. Safe to run twice.
#  1. close open merge requests, delete demo/feature branches (remote + local worktrees)
#  2. delete leftover test pods in securepipe-app (keep the deployment's own pods)
#  3. delete test images in Harbor (repos/tags from demos; the app repo is kept)
#  4. make sure the deployment runs the digest of the latest GREEN main pipeline
#  5. print a short readiness list
# Secrets are read from ~/secrets and never printed.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"

CA="$HOME/lab-certs/lab-rootCA.pem"
GITLAB=https://gitlab.lab.local
HARBOR=https://harbor.lab.local
PROJ=1
ROOT_PAT="$(cat "$HOME/secrets/gitlab-pat")"

api_g() { curl -sS --cacert "$CA" -H "PRIVATE-TOKEN: $ROOT_PAT" "$@"; }

echo "== 1. merge requests + demo branches =="
MRS=$(api_g "$GITLAB/api/v4/projects/$PROJ/merge_requests?state=opened" | python3 -c 'import json,sys; print(" ".join(str(m["iid"]) for m in json.load(sys.stdin)))' || true)
for mr in $MRS; do
    api_g -X PUT "$GITLAB/api/v4/projects/$PROJ/merge_requests/$mr" \
        -H 'Content-Type: application/json' -d '{"state_event":"close"}' >/dev/null \
        && echo "MR !$mr closed" || echo "WARN: MR !$mr not closed"
done
BRANCHES=$(api_g "$GITLAB/api/v4/projects/$PROJ/repository/branches?search=demo" | python3 -c 'import json,sys; print(" ".join(b["name"] for b in json.load(sys.stdin) if b["name"] != "main"))' || true)
FEAT=$(api_g "$GITLAB/api/v4/projects/$PROJ/repository/branches?search=feature" | python3 -c 'import json,sys; print(" ".join(b["name"] for b in json.load(sys.stdin) if b["name"] != "main"))' || true)
for br in $BRANCHES $FEAT; do
    ESC=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1], safe=''))" "$br")
    code=$(api_g -X DELETE "$GITLAB/api/v4/projects/$PROJ/repository/branches/$ESC" -o /dev/null -w '%{http_code}' || true)
    [ "$code" = 204 ] && echo "remote branch $br deleted" || echo "remote branch $br: HTTP $code (already gone?)"
    git worktree remove --force "/tmp/wt-$br" >/dev/null 2>&1 || true
    git branch -D "$br" >/dev/null 2>&1 && echo "local branch $br deleted" || true
done

echo "== 2. test pods in securepipe-app =="
# keep only pods owned by ReplicaSets (i.e. deployment-managed); delete bare/test pods
kubectl -n securepipe-app get pods --no-headers -o custom-columns='N:.metadata.name,OWNER:.metadata.ownerReferences[0].kind' \
  | awk '$2 != "ReplicaSet" && NF==2 {print $1}' \
  | while read -r p; do
        [ -n "$p" ] || continue
        kubectl -n securepipe-app delete pod "$p" --grace-period=0 --force >/dev/null 2>&1 \
            && echo "test pod $p deleted" || echo "test pod $p: already gone"
    done

echo "== 3. test images in Harbor =="
# Harbor admin creds (robot account cannot list/delete repos; never printed)
HARBOR_USER=admin
HARBOR_PASS="$(cat "$HOME/secrets/harbor-admin-password")"
hapi() { curl -sS --cacert "$CA" -u "$HARBOR_USER:$HARBOR_PASS" "$@"; }
for repo in $(hapi "$HARBOR/api/v2.0/projects/securepipe/repositories?page_size=100" \
        | python3 -c 'import json,sys; print(" ".join(r["name"].split("/",1)[1] for r in json.load(sys.stdin)))' || true); do
    case "$repo" in
        app) continue ;;
        task*|demo*|test*)
            code=$(hapi -X DELETE "$HARBOR/api/v2.0/projects/securepipe/repositories/$repo" -o /dev/null -w '%{http_code}' || true)
            [ "$code" = 200 ] && echo "harbor repo $repo deleted" || echo "harbor repo $repo: HTTP $code (already gone?)"
            ;;
        *) echo "harbor repo $repo kept" ;;
    esac
done
# repointed tags inside the app repo (from the Kyverno demos)
for tag in $(hapi "$HARBOR/api/v2.0/projects/securepipe/repositories/app/artifacts?page_size=100&with_tag=true" \
        | python3 -c 'import json,sys; print(" ".join(t["name"] for a in json.load(sys.stdin) for t in a.get("tags") or [] if t["name"].startswith("task")))' || true); do
    code=$(hapi -X DELETE "$HARBOR/api/v2.0/projects/securepipe/repositories/app/artifacts/$tag" -o /dev/null -w '%{http_code}' || true)
    [ "$code" = 200 ] && echo "harbor tag app:$tag deleted" || echo "harbor tag app:$tag: HTTP $code (already gone?)"
done

echo "== 4. deployment runs the latest green main pipeline digest =="
PID=$(api_g "$GITLAB/api/v4/projects/$PROJ/pipelines?ref=main&status=success&per_page=1" \
    | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d[0]["id"] if d else "")' 2>/dev/null || true)
[ -n "$PID" ] || { echo "ERROR: no green main pipeline found" >&2; exit 1; }
SHA=$(api_g "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID" | python3 -c 'import json,sys; print(json.load(sys.stdin)["sha"][0:8])')
KJ=$(api_g "$GITLAB/api/v4/projects/$PROJ/pipelines/$PID/jobs?per_page=100" | python3 -c 'import json,sys; print(next(j["id"] for j in json.load(sys.stdin) if j["name"]=="kaniko-build"))')
TAG="${SHA}-${KJ}"
WANT=$(hapi "$HARBOR/api/v2.0/projects/securepipe/repositories/app/artifacts/$TAG" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["digest"])' 2>/dev/null || true)
if [ -z "$WANT" ]; then
    echo "WARN: no Harbor artifact for tag $TAG (pipeline $PID); deploying latest pushed digest instead"
    WANT=$(hapi "$HARBOR/api/v2.0/projects/securepipe/repositories/app/artifacts?page_size=1&sort=-push_time" \
        | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["digest"])')
fi
CUR=$(kubectl -n securepipe-app get deploy securepipe-app -o jsonpath='{.spec.template.spec.containers[0].image}')
if [ "$CUR" = "harbor.lab.local/securepipe/app@$WANT" ]; then
    echo "deployment already runs the target digest ($WANT)"
else
    kubectl -n securepipe-app set image deployment/securepipe-app app="harbor.lab.local/securepipe/app@$WANT" >/dev/null
    kubectl -n securepipe-app rollout status deployment/securepipe-app --timeout=180s
    echo "deployment updated to $WANT (latest green main pipeline #$PID)"
fi

echo
echo "== readiness =="
for c in edge gitlab vault gitlab-runner; do
    echo "container $c: $(docker inspect --format '{{.State.Health.Status}}' "$c" 2>/dev/null || echo missing)"
done
echo "harbor: $(curl -sS --cacert "$CA" -o /dev/null -w '%{http_code}' "$HARBOR/api/v2.0/health")"
echo "vault sealed: $(curl -sS --cacert "$CA" https://vault.lab.local/v1/sys/health | python3 -c 'import json,sys; print(json.load(sys.stdin)["sealed"])')"
api_g "$GITLAB/api/v4/projects/$PROJ/pipelines?ref=main&per_page=1" \
    | python3 -c 'import json,sys; p=json.load(sys.stdin)[0]; print("latest main pipeline: #%s %s (%s)" % (p["id"], p["status"], p["sha"][:8]))'
echo "k3d node: $(kubectl get node k3d-securepipe-server-0 -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')"
echo "app: $(kubectl -n securepipe-app get deploy securepipe-app -o jsonpath='{.status.readyReplicas}/{.spec.replicas}') ready, image $(kubectl -n securepipe-app get deploy securepipe-app -o jsonpath='{.spec.template.spec.containers[0].image}' | sed 's/.*@/@/')"
echo
echo "URLs (run onprem/demo/start-gui.sh first if not up):"
echo "  Headlamp:         http://127.0.0.1:14466"
echo "  Policy Reporter:  http://127.0.0.1:18082"
echo "  Demo app:         http://127.0.0.1:18080"
echo "READY CHECK DONE"
