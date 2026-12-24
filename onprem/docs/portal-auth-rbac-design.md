# SecurePipe portal: GitLab sign-in, user and group ingestion, RBAC

Status: draft for owner approval, 2026-12-11. Nothing in this note has been applied yet.

## 1. Goal

The operations portal at http://localhost:7007 signs users in with their lab GitLab account.
Users and the `securepipe` group come from GitLab. A permission policy decides who may run which operation.
Guest access ends.

## 2. Verified facts (2026-12-11)

- Portal: Red Hat Developer Hub (RHDH) 2.1.0 from rhdh-local at commit `9bbe02d`. Its config is copied from `onprem/portal/` by `onprem/portal/setup.sh`.
- GitLab 19.5.3 at https://gitlab.lab.local. Node inside the rhdh container reaches GitLab over HTTPS (HTTP 401 without a token), so the container trusts the lab CA.
- GitLab users: `root` (id 1, administrator), `dev1` (id 35), `reviewer1` (id 36). Group `securepipe` (id 34, private): root is Owner, reviewer1 is Maintainer, dev1 is Developer.
- GitLab has no OAuth application.
- The portal token `dashboard-ro` has scope `read_api` only. It cannot create an OAuth application.
- Plugin catalog: GitLab auth provider 0.4.6, GitLab org catalog provider 0.2.24, RBAC page plugin 2.3.6. The RBAC backend (8.1.4) is built into the image and is off: the startup log says `RBAC backend plugin was disabled by application config permission.enabled: false`.
- Today everybody enters as Guest. The guest provider is enabled, and `setup.sh` injects `securepipe-autologin.js`, which preselects Guest.
- The RBAC backend denies requests without a user identity and permissions that no policy allows.
- The join service posts notifications with a static token. The notifications backend code has no permission checks.
- All 14 templates and all catalog entities are owned by a static group `securepipe-team`, whose only member is `guest`.
- Templates: run-pipeline, deploy-image, verify-image, security-overview, admission-policy-test, check-precommit-gitleaks, check-ci-secret, check-mr-workflow, incident-attack, incident-alerts, incident-respond, incident-recover, add-machine, verify-machines.

## 3. Decisions

| # | Decision |
| --- | --- |
| D1 | GitLab is the only sign-in. The guest provider and the auto-login script are removed. |
| D2 | One instance-wide GitLab OAuth application named `SecurePipe Portal`. Redirect URI `http://localhost:7007/api/auth/gitlab/handler/frame`. Confidential. Scope `read_user`. Not trusted, so GitLab asks for consent at first sign-in. |
| D3 | Client id and secret are stored in `~/secrets/gitlab-oauth-portal-client-id` and `~/secrets/gitlab-oauth-portal-client-secret` (mode 600). `setup.sh` writes them to `~/rhdh-local/.env` (mode 600). They are never in git and never printed. |
| D4 | Sign-in maps the GitLab username to the portal user of the same name. |
| D5 | The portal imports users and the group `securepipe` from GitLab every 15 minutes with the existing `dashboard-ro` token. |
| D6 | The GitLab group `securepipe` owns all catalog entities and templates. The static group `securepipe-team` is removed. |
| D7 | Roles: portal-admin for `root`, portal-operator for members of the GitLab group `securepipe`, portal-viewer for every other signed-in GitLab user. |
| D8 | The permission framework is on. Policies come from a file in the repo, reloaded without a restart. |
| D9 | The join service keeps its static token. |

## 4. Sign-in

1. The user opens the portal and sees one button: sign in with GitLab.
2. GitLab asks for consent at first sign-in, then sends the user back to `http://localhost:7007/api/auth/gitlab/handler/frame`.
3. The portal finds the user imported from GitLab and starts the session. The user's name appears in the portal.

The redirect URI uses `localhost` because the portal is always opened as `http://localhost:7007`.

## 5. User and group ingestion

The GitLab org catalog provider imports the group `securepipe` and its three members. Expected entities: `user:default/root`, `user:default/dev1`, `user:default/reviewer1`, `group:default/securepipe`. The group page then lists the real members.

Not verified yet: the exact entity names and annotations the provider writes. This is checked after the first import, before the sign-in page is switched.

## 6. Role matrix

| Capability | portal-admin | portal-operator | portal-viewer |
| --- | --- | --- | --- |
| View catalog, entities, scores and past operation results | yes | yes | yes |
| Run an operation (any of the 14 templates) | yes | yes | no |
| Add a machine to the lab | yes | no | no |
| Manage roles and policies | yes | no | no |
| Who | `root` | `dev1`, `reviewer1` | any other GitLab user |

A viewer sees the operations but cannot start one. The portal answers "not authorized".

## 7. Policy

Roles are bound through the GitLab group, so a new group member becomes an operator at the next import without a config change:

```text
g, group:default/securepipe, role:default/portal-operator
g, user:default/root, role:default/portal-admin
```

Operators may run operations. Admins may also change roles. Everyone signed in may read the catalog.

## 8. Changes in the repo

| File | Change |
| --- | --- |
| `onprem/portal/dynamic-plugins.override.yaml` | enable GitLab auth provider, GitLab org provider, RBAC page; disable guest provider |
| `onprem/portal/app-config.local.yaml` | `signInPage: gitlab`; GitLab provider; org provider schedule; `permission` block |
| `onprem/portal/rbac/rbac-policies.csv` | new: role bindings and permissions |
| `onprem/portal/compose.override.yaml` | mount the policy file read-only; drop the auto-login script mount |
| `onprem/portal/setup.sh` | write the OAuth client id and secret to `.env`; stop injecting the auto-login script |
| `onprem/portal/app-overrides/securepipe-autologin.js` | delete |
| `onprem/portal/catalog/securepipe.yaml`, `gen_operations.py`, `catalog/add-machine.template.yaml`, `onprem/multihost/nodes-ui/server.py` | owner `group:default/securepipe`; remove the static group |
| `onprem/docs/RUNLOG.md` | one entry per finished step |

The current portal files are copied to `onprem/tmp/portal-backup-2026-12-11/` before the first edit. The uncommitted work in the worktree has no other backup.

## 9. Order of work

1. Back up the portal files.
2. Import users and the group. Check the entity names.
3. Create the OAuth application after the owner's OK. Store the secret.
4. Enable GitLab sign-in and remove Guest. Restart rhdh.
5. The owner signs in once.
6. Enable RBAC with the policy file.
7. Check the matrix with real accounts.
8. Record the backup video with a real account.
9. Report the 7 acceptance items.

## 10. Rollback

Set `signInPage: guest`, enable the guest provider, restore the auto-login injection, and run `docker restart rhdh`. The backup from step 1 restores every file.

## 11. Risks

| Risk | Handling |
| --- | --- |
| Nobody can sign in after the switch | Sign-in is switched only after the imported users exist. Rollback takes one restart. |
| `read_api` is not enough for the import | Stop and ask the owner for a token with a wider scope. |
| The deny-by-default policy blocks a page the portal uses | Each page is checked after RBAC is on. Missing read permissions are added to the policy file. |
| The join service loses access | Its notifications path has no permission checks. It is tested after RBAC is on. |
| The sign-in browser cannot resolve `gitlab.lab.local` | From Windows the name resolves today (HTTP 301 seen from Windows). |
| The video needs a human sign-in | The owner types the GitLab password in the recording browser. |

## 12. What the owner approves

1. Creating the OAuth application in GitLab with the values in D2.
2. The role matrix in section 6.
3. GitLab group `securepipe` as the owner of catalog entities and templates.
