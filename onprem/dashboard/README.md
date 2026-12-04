# SecurePipe Flow Monitor (read-only)

Live map of the on-prem SecurePipe lab: GitLab CI stages, Harbor, Vault, DefectDojo, K3s/Kyverno and the
deployed app. Every value comes from a real API response; a failed source shows `unknown` with its error.

## Run

```bash
# once (or to rotate): least-privilege read-only credentials -> onprem/dashboard/.env (0600, gitignored)
python3 ~/securepipe-demo/onprem/dashboard/setup/setup_credentials.py

bash ~/securepipe-demo/onprem/dashboard/start.sh          # start | stop | restart | status
# open http://127.0.0.1:18092/ in the Windows browser
```

The lab must be up first (`onprem/up.sh`). `start.sh` builds the UI on first start (Node 24 LTS user-local in
`~/.local/bin`), starts the collector bound to 127.0.0.1, then checks with Windows `curl.exe` that the WSL
localhost relay really forwards the port. Log: `~/.flow-monitor/collector.log`.

## Reading the screen

Design follows established CI/CD observability patterns: stage-grouped pipeline graph with service map on
demand (as in Kiali), per-run Gantt with critical path (as in Datadog CI Visibility), DORA delivery keys.

- **KPI strip**: Delivery (DORA keys from the last 40 main pipelines: deployments, change lead time
  commit -> deployed, change fail rate *as a proxy* = failed / finished main pipelines, recovery time failed ->
  next green main), Pipelines (success rate, p50/p90 duration, sparkline of the last 20 runs), Security
  (latest scan: critical CVEs + secrets, gate result), Supply chain (signature/SBOM/provenance attached to
  the latest build, Kyverno policies in Enforce, running pod = latest build). Hover a card for its definition.
- **Canvas**: seven stage boxes in pipeline order (Source, Scan, Gate & report, Build, Sign/attest/verify,
  Deploy, Runtime) joined by the stage-order spine; services (DefectDojo, Harbor, Vault, K3s) sit on a rail
  under the stage that uses them; SonarQube and the Harbor image scanner are greyed as not deployed.
  Dependency edges are hidden at rest. They appear, animated, only while the job that moves that data is
  `running` in GitLab, or when you hover/select a node (unrelated nodes dim).
  States: Healthy, Running (spinner), Queued (dashed), Failed, Warning, Unknown, Not deployed.
  Jobs that were not part of the latest pipeline are faded and show `prev #N`.
- **Digest chips**: each image digest has a colour derived from its own hash. When Kaniko, Harbor,
  sign/attest/verify, deploy and the running app show the same chip they handle the same image; during a
  rollout the app still shows the old chip until the new pod runs.
- **Hover** a node: status, current stage, last event. **Click**: side panel with stage timeline, live log
  lines, findings by severity, last error with a link to the full GitLab log, last 10 runs.
- **Bottom**: Gantt of the latest run (queued time hatched, running bar striped, critical path outlined;
  click a row to focus its node) and the last 20 pipelines (bar height = duration, click opens GitLab).
- **Top bar**: lab health (click for the log of recent state changes), latest pipeline, data sources, SSE link.
  If the WSL clock drifts from Windows (it does after sleep), the offset is shown and all times are corrected.

Critical path note: GitLab's job API does not return `needs`, so the path is computed by walking back from
the job that ends last to the latest job that ended before it started.

## API (127.0.0.1:18092, Host must be 127.0.0.1/localhost)

| Endpoint | What |
|---|---|
| `GET /api/state` | full snapshot: sources, overall, pipeline, swimlane, nodes (with details), edges, changes |
| `GET /api/node/{id}` | one node with details |
| `GET /api/stream` | SSE `event: state` with the light snapshot (no node details) on every change |

Poll intervals: GitLab 2 s, Docker 3 s, Vault/K8s 5 s, Harbor 10 s, DefectDojo 30 s. Measured lag behind
GitLab: 3-7 s per job transition.

## Credentials (created by `setup/setup_credentials.py`, never sent to the browser)

| Source | Credential | Can | Verified cannot |
|---|---|---|---|
| GitLab | root PAT `dashboard-ro`, scope `read_api`, 90 days | read API | POST issue -> 403 |
| Harbor | robot `robot$securepipe+dashboard-ro`, 90 days | read repo, artifacts, tags, accessories, referrers | DELETE artifact -> 403 |
| Vault | periodic token (768h, self-renewed), policy `dashboard-ro` | read `transit/keys/cosign` metadata | transit/sign -> 403, KV -> 403 |
| K8s | SA `securepipe-dashboard/dashboard-ro`, ClusterRole `securepipe-dashboard-ro` | get/list pods, nodes, events, deployments, Kyverno policies, PolicyReports | secrets, create, delete -> no |
| Docker | local socket | GET only (enforced in code) | - |
| DefectDojo | none | `/login` reachability only | - |

DefectDojo 3.5 OSS has no roles API and a plain user sees 0 of the engagement's findings, so no read-only
token exists. Findings show `no data` with that reason. To opt in, set `DOJO_TOKEN` in `.env`.

## Not deployed (shown greyed)

- SonarQube: no container, no DNS (Semgrep covers SAST).
- Harbor vulnerability scanner: `/api/v2.0/scanners` is empty, no trivy-adapter. CVE counts come from the CI
  `trivy-fs` artifact (after `.trivyignore`).

## Verify against GitLab

```bash
python3 onprem/dashboard/verify/verify_live.py main                 # reviewer1 runs a main pipeline
python3 onprem/dashboard/verify/verify_live.py mr <branch>          # dev1 opens an MR for <branch>
```

Every 3 s it compares GitLab's job records (root PAT, independent of the collector) with `/api/state`,
checks that edges of running jobs are animated, and prints the failed node's gate facts and error excerpt.
Close the MR / delete the branch afterwards (`onprem/demo/reset-demo.sh`).

## Troubleshooting

- Windows browser cannot connect but `curl` inside WSL works: `wslrelay.exe` holds a stale mapping for the
  port (seen after quick restarts). `start.sh` warns about it; set another free `PORT` in `.env` and restart.
