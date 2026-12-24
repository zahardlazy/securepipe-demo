# Plan: AWS page in the SecurePipe console (add only, change nothing that works)

Date: 12 December 2026. Status: waiting for the owner's approval.

## Goal

After the demo video, the owner must be able to open, in the console (http://127.0.0.1:18095), what happened on AWS:

- every decision of the ECS admission hook: time, ALLOW or DENY, which image, why;
- how each ECS deployment ended: SUCCESSFUL or ROLLBACK_SUCCESSFUL;
- whether the AWS service is running or asleep now.

Today this exists only as the `aws-demo.sh logs` command.

## Rules for this change

1. **Add only.** Every existing page, API, script and data source stays as it is. The only lines that change in existing files are:
   - one menu entry in `App.jsx` (`NAV`) and one route (`page`);
   - one new API route in `app.py`;
   - one paragraph in `README.md`.
2. **Read only on AWS.** The console calls only these read APIs: `logs:FilterLogEvents` on `/aws/lambda/securepipe-lab-admission`; `ecs:ListServiceDeployments`, `ecs:DescribeServiceDeployments` and `ecs:DescribeServices` on `securepipe-lab-service`. It never deploys, starts or stops anything.
3. **AWS is called only when the page is open.** The result is cached for 60 s and the page refreshes every 60 s. Nothing runs in the background, and the cost stays inside the free tier.
4. **AWS asleep or unreachable is not an error for the rest of the console.** The AWS page shows "Asleep" or "No data from AWS" with the reason. The rest of the console does not wait for AWS and does not depend on it.
5. **Same look as the other pages:**
   - Primer components;
   - GitLab status marks;
   - a Grafana-style row of one-value figures;
   - tables like Incidents and Images;
   - times shown as "4h ago" with the full time on hover, plus UTC in the detail.

## Credentials: owner to choose

| Option | What | For | Against |
|---|---|---|---|
| **B (recommended)** | A new IAM user `securepipe-lab-console-reader` that has only the four read rights above. It is created by Terraform in `onprem/aws/console-reader/`, the same pattern as `onprem/aws/operator`. Its key goes straight to profile `securepipe-console` in `~/.aws/credentials` and never into the repository. | Least privilege, and matches the README ("read-only credentials"). A leak of this key can only read logs. | Needs one admin sign-in by the owner (`aws login --profile securepipe`), because the operator key cannot create IAM users. Creating the user and key needs the owner's yes. |
| A | The console uses the existing operator profile `securepipe-key`, and the code calls only the four read APIs. | Nothing new on AWS, no sign-in. | The console process holds a key that can deploy and delete on AWS. This breaks the console's read-only rule, and a reviewer will ask about it. |

## Files

New:
- `console/backend/aws.py`: calls the AWS CLI with the chosen profile and parses the hook lines (same regex as `aws-demo.sh logs`). Returns `{service, decisions[], deployments[], window, checked_at, error}`.
- `console/backend/test_aws.py`: parser test on real hook lines from 12/12. Covers ALLOW, DENY, "unknown image" and lines that are not decisions.
- `console/frontend/src/pages/Aws.jsx`: the page.
- `aws/console-reader/main.tf` and `make-key.sh` (option B only).

Changed (additions only): `backend/app.py` (+1 route `GET /api/aws?days=1|7|30`), `frontend/src/App.jsx` (+1 menu entry under Operate, +1 route), `README.md` (+1 table row, +1 paragraph on the AWS key).

## The page

- Title "AWS", subtitle "The same signed image on Amazon ECS (Sydney). Read only."
- One row of figures: Service (Running n/n · Asleep) · Allowed · Denied · Last decision (time ago). The window is chosen with a segmented control: 24 hours / 7 days / 30 days. The log group keeps 30 days.
- Box "Admission decisions", a table with these columns:
  - Decision: a GitLab mark, green ALLOW or red DENY;
  - Image: short digest; it links to the Images page when Harbor has the same digest, which shows that this is the image signed in the lab;
  - Reason;
  - When.

  A filter sets All / Allowed / Denied.
- Box "ECS deployments": a table with status (SUCCESSFUL green, ROLLBACK_SUCCESSFUL red with "rolled back, the image never started") and the time.
- A link "Open in CloudWatch", for people who have an AWS sign-in.
- Search (`/`) finds the page by name, through the existing `PAGES` list.

## Checks before saying done

1. `python -m backend.test_logs` (existing) and `python -m backend.test_aws` (new) pass.
2. `npm run build` passes, with no new warnings.
3. `curl /api/aws?days=1` returns the 06:57:04 ALLOW and the 06:59:09 DENY of the video, exactly as `aws-demo.sh logs 2026-12-12` shows them.
4. Regression: every existing page loads and shows the same data as before in the browser, in light and dark:
   - Overview;
   - Pipelines, #234 failed log and #236 jobs;
   - a job log;
   - Incidents and #77;
   - Images;
   - Services and one service log;
   - System map;
   - Activity.

   `/api/state` gives the same keys as before.
5. AWS profile missing or offline: the page shows the reason, and the other pages are unaffected.

## Restart

New backend code loads only on a restart: `bash onprem/console/start.sh restart` (about 5 s without a console). The console is running from this worktree (pid file `~/.securepipe-console/console.pid`). The restart needs the owner's yes.

## Undo

Nothing is committed until the owner says so. To undo: `git checkout -- onprem/console` plus removing the new files, then `frontend/build.sh` and `start.sh restart`. Option B: `terraform destroy` in `aws/console-reader/` removes the user and its key.

## After that: monitoring review (report only, no stuffing)

Go through the flow commit → scan → build → SBOM → sign → push → admission → run → incident → AWS. For each step, note where the console shows it, where else it is visible (Grafana, GitLab, Harbor) and what nobody can see. Already known:

- DefectDojo findings are not in the console (no read-only role).
- Kyverno deny events vanish from K3s after about 1 h; the incident keeps them.
- GitHub Actions runs are not in the console.
- Machine 2 shows Warning while it is switched off.

Report the gaps, and add only what the owner approves.
