# SecurePipe console

Read-only operations console for the on-prem lab: http://127.0.0.1:18095/. It carries everything the Flow Monitor
(`onprem/dashboard`, port 18092, unchanged) shows, and adds a page and an address for each thing, full logs,
pipeline history, incidents and images. Components are Primer (GitHub, MIT); colours, type (GitLab Sans and GitLab Mono, OFL),
status marks, sidebar groups and the pipeline graph follow GitLab; the figures follow Grafana's one-value panels (`frontend/src/theme.css`).

```bash
bash onprem/console/start.sh        # start | stop | restart | status
```

| Page | What it answers |
|---|---|
| Overview | Who sent what last, how far it got and why it stopped; open incidents; figures; service state |
| Pipelines | Every run, filtered by status or text; per run: reason of a failure, graph, jobs, failed jobs, timeline with queue time and critical path |
| Job | Full log (search, errors only, follow, copy, download) with findings, gate decision, commit and artifacts |
| Incidents | Workloads that Kyverno blocked (GitLab issues labelled `admission-deny`), each as a timeline: blocked, reported, action taken, resolved |
| Search (press `/`) | Goes to a page, service, incident, job or pipeline number |
| Images | Newest Harbor images: signature, SBOM, provenance, vulnerabilities, which one is running |
| Services | State, containers, pods, nodes, policies, and the log of every container and pod |
| System map | Stage map; hover shows what talks to what, click opens the page |
| Activity | State changes since the console started |

Actions (verify, deploy, quarantine) stay in the portal, where the GitLab role is checked; *Operations* links there.

## Data and credentials

`~/.securepipe-console/env` (0600) holds the same read-only credentials as the Flow Monitor; `start.sh` creates it from
`onprem/dashboard/.env`. To renew: run `onprem/dashboard/setup/setup_credentials.py`, delete the env file, restart.
Pod logs need `kubectl apply -f onprem/console/k8s/console-logs.yaml` (`pods/log` in `kyverno` and `securepipe-app` only).
Container logs are limited to the containers of the service being viewed. Tokens and passwords in logs are masked by
pattern (`backend/logs.py`, checked by `.venv/bin/python -m backend.test_logs`), which cannot catch every possible format.
The console has no sign-in of its own: it listens on 127.0.0.1 only, so anyone who can use this machine can read it.

DefectDojo findings are not shown because it has no read-only role.
