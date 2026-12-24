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
| Alerts | The Prometheus alert rules (service down, metrics unreachable, certificate expiring), what fires now and what fired in the last 7 days |
| Audit | Who used the Vault signing key, CI logins, every root-token use, requests Vault refused, and pushes the main-branch hook refused |
| AWS | What the ECS admission hook decided (ALLOW/DENY, image, reason) and how each ECS deployment ended, over 24 h, 7 or 30 days; whether the service runs or sleeps |

Actions (verify, deploy, quarantine) stay in the portal, where the GitLab role is checked; *Operations* links there.

## Data and credentials

`~/.securepipe-console/env` (0600) holds the same read-only credentials as the Flow Monitor; `start.sh` creates it from
`onprem/dashboard/.env`. To renew: run `onprem/dashboard/setup/setup_credentials.py`, delete the env file, restart.
Pod logs need `kubectl apply -f onprem/console/k8s/console-logs.yaml` (`pods/log` in `kyverno` and `securepipe-app` only).
Container logs are limited to the containers of the service being viewed. Tokens and passwords in logs are masked by
pattern (`backend/logs.py`, checked by `.venv/bin/python -m backend.test_logs`), which cannot catch every possible format.
The console has no sign-in of its own: it listens on 127.0.0.1 only, so anyone who can use this machine can read it.

DefectDojo findings are not shown because it has no read-only role.

The AWS page uses the AWS CLI with profile `securepipe-console`: IAM user `securepipe-lab-console-reader`, which can
only read the hook's log group and describe the lab service (`onprem/aws/console-reader`). Create or renew its key with
`onprem/aws/console-reader/make-key.sh` after `aws login --profile securepipe`; the key goes straight into
`~/.aws/credentials`. AWS is asked only while the page is open (cached 60 s); the hook's log is kept 30 days. Account
numbers are masked. Parser check: `.venv/bin/python -m backend.test_aws`.

The Audit page reads two log files through Docker GET (archive), only while it is open: the Vault audit log
`/vault/logs/audit.log` (turn on once with `onprem/vault/enable-audit.sh`; `up.sh` rotates it past 32 MB with
`onprem/vault/rotate-audit.sh`; values are HMAC-hashed by Vault) and `/var/log/gitlab/gitaly/securepipe-refused-push.log`
in GitLab (written by `onprem/gitlab-hooks/pre-receive`, rotated by GitLab's own logrotate). The Alerts page reads
Prometheus on the lab network; the rules are `onprem/monitoring/prometheus/alerts.yml`, unit-tested with
`docker exec sp-prometheus promtool test rules /etc/prometheus/alerts.test.yml`. Parser check: `backend.test_audit`.
