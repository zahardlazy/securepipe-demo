import { UnderlineNav } from "@primer/react";
import { useNodeDetail } from "../live.js";
import LogViewer from "../LogViewer.jsx";
import { Box, Crumbs, Loading, Meta, StateIcon, StatePill, refName, stateOf, statusText, useApi } from "../ui.jsx";
import { STATE_LABEL, fmtAgo, fmtDuration, fmtTime, shortDigest } from "../format.js";
import { SERVICES } from "./Overview.jsx";

const WHAT = { gitlab: "Source code, merge requests and pipelines", harbor: "Image registry", vault: "Signing key and short-lived credentials", k3s: "Kubernetes cluster",
  kyverno: "Decides which images may run", defectdojo: "Findings from every scan", "sonarqube-server": "Code quality", "harbor-scanner": "Scans pushed images", app: "The deployed application" };
const LINK = { gitlab: "https://gitlab.lab.local", harbor: "https://harbor.lab.local", vault: "https://vault.lab.local/ui/", defectdojo: "https://defectdojo.lab.local",
  "sonarqube-server": "https://sonarqube.lab.local", k3s: "http://127.0.0.1:14466/" };
const POD_NS = { kyverno: "kyverno", app: "securepipe-app" };

export function ServicesPage({ byId }) {
  return (
    <div className="page"><h1 className="title">Services</h1>
      <Box pad={false}><table className="tbl"><thead><tr><th>Status</th><th>Service</th><th>Details</th><th>Log</th></tr></thead><tbody>
        {SERVICES.map((id) => byId[id]).filter(Boolean).map((n) => (
          <tr key={n.id}><td><span className="row nowrap"><StateIcon state={n.state} />{STATE_LABEL[n.state]}</span></td>
            <td className="nowrap"><a className="strong" href={`#/services/${n.id}`}>{n.label}</a><div className="small muted">{WHAT[n.id]}</div></td>
            <td className="small">{n.summary}</td><td className="nowrap"><a href={`#/services/${n.id}/logs`}>View log</a></td></tr>))}
      </tbody></table></Box></div>
  );
}

function Table({ title, aside, head, rows }) {
  return (
    <Box title={title} aside={aside} pad={false}><table className="tbl"><thead><tr>{head.map((h) => <th key={h}>{h}</th>)}</tr></thead>
      <tbody>{rows.map((r, i) => <tr key={i}>{r.map((c, k) => <td key={k}>{c}</td>)}</tr>)}</tbody></table></Box>
  );
}
const St = ({ ok, children }) => <span className="row nowrap"><StateIcon state={ok ? "healthy" : "failed"} />{children}</span>;
const Mono = ({ children }) => <span className="mono">{children}</span>;

function Runs({ id, runs, now }) {
  if (!runs.length) return null;
  if ("reason" in runs[0]) return <Table title="Policy events" head={["Reason", "Message", "When"]} rows={runs.map((e) => [e.reason, e.message, fmtAgo(e.time, now)])} />;
  if ("digest" in runs[0]) {
    return <Table title="Newest images" aside={<a className="small" href="#/images">View all</a>} head={["Tag", "Digest", "Pushed"]}
      rows={runs.map((a) => [a.tags.join(", ") || "untagged", <Mono>{shortDigest(a.digest)}</Mono>, fmtAgo(a.push_time, now)])} />;
  }
  return <Table title={id === "gitlab" ? "Last pipelines" : "Last jobs that used it"} head={["Status", "Run", "Branch", "Duration", "Started"]}
    rows={runs.map((r) => [<span className="row nowrap"><StateIcon state={stateOf(r.status, r.allow_failure)} />{statusText(r.status)}</span>,
      <a href={r.pipeline_id ? `#/jobs/${r.id}` : `#/pipelines/${r.id}`}>{r.name ? `${r.name} in #${r.pipeline_id}` : `#${r.id}`}</a>,
      refName(r.ref), r.duration != null ? fmtDuration(r.duration) : "–", fmtAgo(r.created_at, now)])} />;
}

function Facts({ n, now }) {
  const d = n.details; const id = n.id;
  const log = (src) => <a href={`#/services/${id}/logs?source=${encodeURIComponent(src)}`}>View log</a>;
  return (
    <>
      {d.problems?.length ? <Box title="Needs attention" pad={false}>{d.problems.map((p) => (
        <div className="item" key={p}><StateIcon state={n.state === "failed" ? "failed" : "warning"} /><span className="grow">{p}</span></div>))}</Box> : null}
      {d.policy_reports?.failing?.length ? <Table title="Failing policy results" head={["Resource", "Still runs", "Policy", "Reason"]}
        rows={d.policy_reports.failing.map((f) => [f.resource, f.in_use ? "Yes" : "No", `${f.policy} / ${f.rule}`, f.message])} /> : null}
      {d.policies ? <Table title="Policies" aside={<span className="small muted">{d.policy_reports?.summary?.pass || 0} results pass</span>}
        head={["Status", "Policy", "Mode"]} rows={d.policies.map((p) => [<St ok={p.ready === "True"}>{p.ready === "True" ? "Ready" : "Not ready"}</St>, p.name, p.failure_actions.join(", ") || "–"])} /> : null}
      {d.nodes ? <Table title="Nodes" head={["Status", "Node", "Version"]} rows={d.nodes.map((x) => [<St ok={x.ready === "True"}>{x.ready === "True" ? "Ready" : "Not ready"}</St>, x.name, x.kubelet])} /> : null}
      {d.health?.components ? <Table title="Components" head={["Status", "Component"]} rows={d.health.components.map((c) => [<St ok={c.status === "healthy"}>{c.status}</St>, c.name])} /> : null}
      {d.runners ? <Table title="Runners" head={["Status", "Runner"]} rows={d.runners.map((r) => [<St ok={r.online}>{r.status}</St>, `#${r.id} ${r.description || ""}`])} /> : null}
      {d.pods?.length ? <Table title="Pods" head={["Status", "Pod", "Restarts", "Started", "Log"]}
        rows={d.pods.map((p) => [<St ok={p.ready}>{p.phase}</St>, <Mono>{p.name}</Mono>, p.restarts, fmtAgo(p.started, now), POD_NS[id] ? log(`pod:${POD_NS[id]}/${p.name}`) : null])} /> : null}
      {d.containers?.length ? <Table title="Containers" head={["Status", "Container", "Health", "Restarts", "Started", "Log"]}
        rows={d.containers.map((c) => [<St ok={c.status === "running" && c.health !== "unhealthy"}>{c.status}</St>, <Mono>{c.name}</Mono>, c.health || "No check", c.restarts, fmtAgo(c.started_at, now), log(`container:${c.name}`)])} /> : null}
      {d.events?.length ? <Table title="Recent events" head={["Type", "Reason", "Message", "When"]} rows={d.events.map((e) => [e.type, e.reason, e.message, fmtAgo(e.time, now)])} /> : null}
      <Runs id={id} runs={d.runs || []} now={now} />
    </>
  );
}

function Side({ n }) {
  const d = n.details; const key = d.transit_key;
  return (
    <aside><Meta rows={[
      ["Version", d.version || d.health?.version],
      ["Data error", n.error],
      ["Sealed", n.id === "vault" ? (d.health?.sealed ? "Yes" : "No") : null],
      ["Signing key", key ? (key.present ? `${key.name}, ${key.type}, version ${key.latest_version}` : key.error) : null],
      ["Running image", d.running_digests?.length ? d.running_digests.map((x) => <div key={x} className="mono">{shortDigest(x)}</div>) : null],
      ["Latest build", d.expected_digest ? <><Mono>{shortDigest(d.expected_digest)}</Mono> from <a href={`#/pipelines/${d.expected_from_pipeline}`}>#{d.expected_from_pipeline}</a></> : null],
      ["Replicas", d.deployment ? `${d.deployment.ready} of ${d.deployment.replicas} ready` : null],
      ["Newest build has", d.latest_built_attached ? Object.entries(d.latest_built_attached).map(([k, v]) => <St key={k} ok={v}>{k}</St>) : null],
      ["Findings", d.findings?.active_by_severity ? Object.entries(d.findings.active_by_severity).map(([k, v]) => <div key={k}>{v} {k.toLowerCase()}</div>) : d.findings_error],
      ["Last event", n.last_event ? fmtTime(n.last_event) : null],
      ["Summary", n.summary],
    ]} /></aside>
  );
}

function Log({ id, source }) {
  const base = `/api/services/${id}/log`;
  const { data } = useApi(`${base}?tail=10`, 0);
  const url = `${base}?tail=1000${source ? `&source=${encodeURIComponent(source)}` : ""}`;
  return <LogViewer key={url} url={url} live name={(source || id).replace(/[:/]/g, "-")} source={source || data?.source} sources={data?.sources}
    onSource={(s) => { window.location.hash = `#/services/${id}/logs?source=${encodeURIComponent(s)}`; }} />;
}

export function ServicePage({ id, tab = "details", snap, byId, now, query }) {
  const { detail: n, error } = useNodeDetail(id, snap?.version);
  const head = n || byId[id];
  if (!head) return <div className="page"><Crumbs items={[["Services", "#/services"], [id]]} /><Loading error={error} what="this service" /></div>;
  return (
    <div className={`page ${tab === "logs" ? "page-full" : ""}`}>
      <Crumbs items={[["Services", "#/services"], [head.label]]} />
      <div className="row"><h1 className="title">{head.label}</h1><StatePill state={head.state} /><span className="muted grow">{WHAT[id]}</span>
        {LINK[id] ? <a href={LINK[id]} target="_blank" rel="noreferrer">Open {head.label}</a> : null}</div>
      <UnderlineNav aria-label="Service views">{[["details", "Details"], ["logs", "Logs"]].map(([t, l]) => (
        <UnderlineNav.Item key={t} href={`#/services/${id}/${t}`} aria-current={tab === t ? "page" : undefined}>{l}</UnderlineNav.Item>))}</UnderlineNav>
      {tab === "logs" ? <Log id={id} source={query.get("source")} /> : !n?.details ? <Loading error={error} what="details" />
        : <div className="split"><div className="stack"><Facts n={n} now={now} /></div><Side n={n} /></div>}
    </div>
  );
}
