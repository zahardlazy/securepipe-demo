#!/usr/bin/env python3
"""Writes grafana/dashboards/*.json. Every panel reads a live source; nothing is typed in by hand.

Layout follows GitLab's security dashboard and Grafana's dashboard guidance: state first,
then the work queues, then trends, then the resources underneath. Red is kept for things
that need action now; every queue row links to the place where the work is done.
"""
import json
from pathlib import Path

OUT = Path(__file__).resolve().parent / "grafana/dashboards"
GL = "https://gitlab.lab.local/securepipe/securepipe-demo"
HB = "https://harbor.lab.local/harbor/projects/2/repositories/app"
PORTAL = "http://localhost:7007/create/templates/default"
PROM = {"type": "prometheus", "uid": "prom"}
RED, ORANGE, YELLOW, GREEN, BLUE, GREY = "#E02F44", "#F2994A", "#E5B93C", "#4CAF7D", "#5794F2", "#8E9AAF"
_id = 0


def inf(uid):
    return {"type": "yesoreyeram-infinity-datasource", "uid": uid}


def col(selector, text, typ="string"):
    return {"selector": selector, "text": text, "type": typ}


def api(uid, url, root, columns, ref="A", body=None, fmt="table", params=()):
    opts = {"method": "GET", "params": [{"key": k, "value": v} for k, v in params]}
    if body:
        opts = {"method": "POST", "body_type": "raw", "body_content_type": "application/json", "data": json.dumps(body)}
    # Infinity evaluates JSONata only in root_selector, so the row is shaped there and columns are plain keys.
    shaped = f"$append([], ({root}).{{" + ", ".join(f'"c{i}": {c["selector"]}' for i, c in enumerate(columns)) + "})"
    columns = [{**c, "selector": f"c{i}"} for i, c in enumerate(columns)]
    return {"refId": ref, "datasource": inf(uid), "type": "json", "source": "url", "parser": "backend", "format": fmt,
            "url": url, "url_options": opts, "root_selector": shaped, "columns": columns, "filters": []}


def gql(root, query, columns, ref="A", fmt="table"):
    return api("gitlab", "/api/graphql", root, columns, ref, {"query": query}, fmt)


def prom(expr, legend="", ref="A", instant=False):
    return {"refId": ref, "datasource": PROM, "expr": expr, "legendFormat": legend, "instant": instant, "range": not instant}


def panel(kind, title, x, y, w, h, targets, desc="", options=None, defaults=None, overrides=(), transforms=(), links=(), **extra):
    global _id
    _id += 1
    if kind != "timeseries" and targets and "columns" in targets[0]:   # the backend sorts columns by name
        order = {c["text"]: i for i, c in enumerate(targets[0]["columns"])}
        transforms = [*transforms, {"id": "organize", "options": {"indexByName": order}}]
    return {"id": _id, "type": kind, "title": title, "description": desc, "gridPos": {"x": x, "y": y, "w": w, "h": h},
            "datasource": targets[0]["datasource"] if targets else PROM, "targets": targets, "options": options or {},
            "fieldConfig": {"defaults": defaults or {}, "overrides": list(overrides)},
            "transformations": list(transforms), "links": [{"title": t, "url": u, "targetBlank": True} for t, u in links], **extra}


def row(title, y):
    global _id
    _id += 1
    return {"id": _id, "type": "row", "title": title, "collapsed": False, "gridPos": {"x": 0, "y": y, "w": 24, "h": 1}, "panels": []}


def steps(*pairs):
    return {"mode": "absolute", "steps": [{"color": c, "value": v} for v, c in pairs]}


def by(name, **props):
    return {"matcher": {"id": "byName", "options": name}, "properties": [{"id": k.replace("__", "."), "value": v} for k, v in props.items()]}


def stat(title, x, w, targets, desc, thresholds, link, unit="none", decimals=None, text_by=None, overrides=(), y=0, **opt):
    d = {"unit": unit, "thresholds": thresholds, "color": {"mode": "thresholds"}, "noValue": "no data"}
    if decimals is not None:
        d["decimals"] = decimals
    return panel("stat", title, x, y, w, 4, targets, desc,
                 {"colorMode": "value", "graphMode": opt.get("graph", "none"), "justifyMode": "auto", "textMode": opt.get("text", "value"),
                  "reduceOptions": {"calcs": ["lastNotNull"], "fields": opt.get("fields", ""), "values": False}, "orientation": "vertical", "wideLayout": True},
                 d, overrides, links=[link])


PIPES = ('{project(fullPath:"securepipe/securepipe-demo"){pipelines(first:%d%s){nodes{id iid status duration createdAt ref path '
         'user{username} jobs(statuses:[FAILED]){nodes{name}}}}}}')
NODES = "data.project.pipelines.nodes"
SCAN = "scan_overview.*.summary.summary"
ART = ("/api/v2.0/projects/securepipe/repositories/app/artifacts", [("page_size", "100"), ("with_scan_overview", "true"), ("with_tag", "true"), ("sort", "-push_time")])
sev = lambda s: f'$exists({SCAN}.{s}) ? {SCAN}.{s} : 0'
CLOSE = {"lineWidth": 2, "fillOpacity": 8, "showPoints": "auto", "pointSize": 6, "spanNulls": True, "axisBorderShow": False}


def status_cell(name, mapping):
    return by(name, **{"custom.cellOptions": {"type": "color-text"}, "custom.width": 110,
                       "mappings": [{"type": "value", "options": {k: {"text": t, "color": c, "index": i} for i, (k, (t, c)) in enumerate(mapping.items())}}]})


def operations():
    p = []
    # ---- state ----
    p.append(stat("Open incidents", 0, 4,
        [api("gitlab", "/api/v4/projects/1/issues_statistics", "statistics.counts", [col("opened", "Open", "number")], params=[("labels", "admission-deny")])],
        "Deployments that Kyverno blocked and nobody has closed yet. Each one is a GitLab issue.",
        steps((None, GREEN), (1, ORANGE)), ("Open the queue", f"{GL}/-/issues/?label_name=admission-deny&state=opened")))
    p.append(stat("Findings in the newest image", 4, 8,
        [api("harbor", ART[0], "$[0]", [col(sev("Critical"), "Critical", "number"), col(sev("High"), "High", "number"),
                                         col(sev("Medium"), "Medium", "number"), col(sev("Low"), "Low", "number")], params=[("page_size", "1"), *ART[1][1:]])],
        "Trivy scan of the newest image in Harbor, by severity.", steps((None, GREY)), ("Open in Harbor", HB), text="value_and_name",
        overrides=[by("Critical", thresholds=steps((None, GREEN), (1, RED))), by("High", thresholds=steps((None, GREEN), (1, ORANGE))),
                   by("Medium", thresholds=steps((None, GREEN), (1, YELLOW)))]))
    p[-1]["options"]["orientation"] = "auto"
    p.append(stat("Pipeline pass rate", 12, 4,
        [gql("$", PIPES % (50, ',ref:"main"'), [col(f'$round($count({NODES}[status="SUCCESS"]) / $count({NODES}[status="SUCCESS" or status="FAILED"]) * 100, 1)', "Success rate", "number")])],
        "Share of finished pipelines on main that passed, last 50 runs.", steps((None, RED), (70, ORANGE), (90, GREEN)),
        ("Open pipelines", f"{GL}/-/pipelines?ref=main"), unit="percent", decimals=0))
    p.append(stat("Lead time", 16, 4,
        [gql("$", PIPES % (20, ',ref:"main",status:SUCCESS'), [col(f"$average({NODES}.duration)", "Average", "number")])],
        "Average time of a successful pipeline on main, from commit to the signed image running on K3s. Last 20 runs.",
        steps((None, GREEN), (900, ORANGE)), ("CI/CD analytics", f"{GL}/-/pipelines/charts"), unit="s", decimals=0))
    p.append(stat("Services down", 20, 4, [prom('count(probe_success == 0) or vector(0)', "Down", instant=True)],
        "Platform services that do not answer their health endpoint right now.", steps((None, GREEN), (1, RED)), ("Open catalog", "http://localhost:7007/catalog")))

    # ---- queues ----
    p.append(row("Needs attention", 4))
    p.append(panel("table", "Blocked deployments", 0, 5, 13, 10,
        [api("gitlab", "/api/v4/projects/1/issues", "$", [
            col("iid", "Issue", "number"), col("created_at", "Blocked", "timestamp"),
            col('$substringAfter($substringBefore(title, ": "), "] ")', "Policy"), col('$replace($substringAfter(title, ": "), " securepipe-app/", " ")', "Workload"),
            col('$exists(assignee.username) ? assignee.username : "unassigned"', "Owner"), col("web_url", "url")],
            params=[("labels", "admission-deny"), ("state", "opened"), ("per_page", "50")])],
        "Open incidents, newest first. Select the issue to investigate, assign or close it.",
        {"cellHeight": "sm", "showHeader": True, "footer": {"show": False}},
        {"custom": {"align": "left"}},
        [by("Issue", **{"custom.width": 70, "unit": "prefix:#", "links": [{"title": "Open issue", "url": "${__data.fields.url}", "targetBlank": True}]}),
         by("Blocked", **{"custom.width": 130, "unit": "dateTimeFromNow"}), by("Policy", **{"custom.width": 310}),
         by("Owner", **{"custom.width": 110}), by("url", **{"custom.hideFrom.viz": True})],
        links=[("All incidents", f"{GL}/-/issues/?label_name=admission-deny")]))
    p.append(panel("table", "Failed pipelines", 13, 5, 11, 10,
        [gql(NODES, PIPES % (30, ",status:FAILED"), [
            col("$substringAfter(path, \"pipelines/\")", "Pipeline"), col("createdAt", "Started", "timestamp"),
            col('$contains(ref, "merge-requests") ? "MR !" & $substringBefore($substringAfter(ref, "merge-requests/"), "/") : ref', "Change"),
            col('$join(jobs.nodes.name, ", ")', "Failed checks"), col("user.username", "By"), col("path", "path")])],
        "Runs that stopped at a control, newest first. The failed check says which control.",
        {"cellHeight": "sm", "showHeader": True}, {"custom": {"align": "left"}},
        [by("Pipeline", **{"custom.width": 85, "unit": "prefix:#", "links": [{"title": "Open pipeline", "url": "https://gitlab.lab.local${__data.fields.path}", "targetBlank": True}]}),
         by("Started", **{"custom.width": 125, "unit": "dateTimeFromNow"}), by("Change", **{"custom.width": 120}), by("By", **{"custom.width": 85}),
         by("path", **{"custom.hideFrom.viz": True})],
        links=[("All failed pipelines", f"{GL}/-/pipelines?status=failed")]))

    # ---- trends ----
    p.append(row("Delivery and risk over time", 15))
    per_day = (f'$each({NODES}{{$substring(createdAt, 0, 10): $}}, function($runs, $day) {{{{"day": $day & "T12:00:00Z", '
               '"ok": $count($runs[status="SUCCESS"]), "bad": $count($runs[status="FAILED"])}})')
    p.append(panel("timeseries", "Pipeline runs per day", 0, 16, 12, 8,
        [gql(per_day, PIPES % (100, ""), [col("day", "time", "timestamp"), col("ok", "Passed", "number"), col("bad", "Failed", "number")], fmt="timeseries")],
        "Finished pipelines by the day they started, last 100 runs.",
        {"legend": {"displayMode": "list", "placement": "bottom", "showLegend": True}, "tooltip": {"mode": "multi"}},
        {"decimals": 0, "min": 0, "custom": {"drawStyle": "bars", "barMaxWidth": 22, "barWidthFactor": 0.8, "fillOpacity": 85, "lineWidth": 0,
                                             "showPoints": "never", "stacking": {"mode": "normal"}, "axisBorderShow": False}},
        [by("Passed", color={"mode": "fixed", "fixedColor": GREEN}), by("Failed", color={"mode": "fixed", "fixedColor": RED})]))
    p.append(panel("timeseries", "Image findings by build", 12, 16, 12, 8,
        [api("harbor", ART[0], f"$[$exists({SCAN}.High)]", [col("push_time", "time", "timestamp"), col(sev("Critical"), "Critical", "number"),
            col(sev("High"), "High", "number"), col(sev("Medium"), "Medium", "number"), col(sev("Low"), "Low", "number")], fmt="timeseries", params=ART[1])],
        "Trivy result of each image pushed to Harbor. A step up means a build brought new findings in.",
        {"legend": {"displayMode": "table", "placement": "right", "showLegend": True, "calcs": ["lastNotNull"]}, "tooltip": {"mode": "multi", "sort": "desc"}},
        {"custom": CLOSE, "min": 0},
        [by(n, color={"mode": "fixed", "fixedColor": c}) for n, c in (("Critical", RED), ("High", ORANGE), ("Medium", YELLOW), ("Low", BLUE))],
        transforms=[{"id": "sortBy", "options": {"sort": [{"field": "time", "desc": False}]}}]))

    # ---- platform ----
    p.append(row("Platform", 24))
    p.append(panel("state-timeline", "Service availability", 0, 25, 12, 8, [prom("probe_success", "{{service}}")],
        "Health endpoint of each service through the TLS edge, checked every 30 s.",
        {"showValue": "never", "rowHeight": 0.75, "mergeValues": True, "legend": {"showLegend": False}, "tooltip": {"mode": "single"}},
        {"custom": {"fillOpacity": 85, "lineWidth": 0}, "color": {"mode": "thresholds"}, "thresholds": steps((None, RED), (1, GREEN)),
         "mappings": [{"type": "value", "options": {"0": {"text": "Down", "color": RED}, "1": {"text": "Up", "color": GREEN}}}]}, timeFrom="1h"))
    p.append(panel("timeseries", "Admission decisions", 12, 25, 6, 8,
        [prom('sum(increase(kyverno_admission_requests_total{resource_kind="Pod",resource_request_operation="create",request_allowed="true",request_webhook="ValidatingWebhookConfiguration"}[5m]))', "Allowed"),
         prom('sum(increase(kyverno_admission_requests_total{resource_kind="Pod",resource_request_operation="create",request_allowed="false"}[5m]))', "Blocked", "B")],
        "Pods that asked to start, as counted by Kyverno (5-minute windows).", {"legend": {"displayMode": "list", "placement": "bottom", "showLegend": True}, "tooltip": {"mode": "multi"}},
        {"decimals": 0, "min": 0, "custom": {"drawStyle": "bars", "fillOpacity": 80, "lineWidth": 0, "stacking": {"mode": "normal"}, "axisBorderShow": False}},
        [by("Allowed", color={"mode": "fixed", "fixedColor": GREEN}), by("Blocked", color={"mode": "fixed", "fixedColor": RED})], timeFrom="1h"))
    p.append(panel("table", "Cluster nodes", 18, 25, 6, 8,
        [api("k3s", "/api/v1/nodes", "items", [col("metadata.name", "Node"), col('status.conditions[type="Ready"].status', "Ready")])],
        "K3s nodes. Unknown or False means the machine is off or unreachable.", {"cellHeight": "sm", "showHeader": True}, {"custom": {"align": "left"}},
        [status_cell("Ready", {"True": ("Ready", GREEN), "Unknown": ("Not ready", RED), "False": ("Not ready", RED)})]))
    return {"uid": "operations", "title": "Operations", "tags": ["securepipe"], "timezone": "browser", "schemaVersion": 41, "editable": False,
            "refresh": "1m", "time": {"from": "now-40d", "to": "now"}, "graphTooltip": 1, "panels": p, "templating": {"list": []}, "annotations": {"list": []},
            "links": [{"type": "link", "title": t, "url": u, "icon": i, "targetBlank": True, "tooltip": d, "asDropdown": False, "tags": [], "includeVars": False, "keepTime": False}
                      for t, u, i, d in (("Deploy image", f"{PORTAL}/deploy-image", "bolt", "Run in the portal"), ("Verify image", f"{PORTAL}/verify-image", "bolt", "Run in the portal"),
                                         ("Quarantine image", f"{PORTAL}/incident-respond", "bolt", "Run in the portal"), ("GitLab", GL, "external link", ""),
                                         ("Harbor", HB, "external link", ""), ("Vault", "https://vault.lab.local/ui/", "external link", ""))]}


OUT.mkdir(parents=True, exist_ok=True)
(OUT / "operations.json").write_text(json.dumps(operations(), indent=1) + "\n")
