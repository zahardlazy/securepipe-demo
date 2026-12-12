import { Button } from "@primer/react";
import { LinkExternalIcon } from "@primer/octicons-react";
import { Crumbs, Loading, StatePill, useApi } from "../ui.jsx";
import { fmtAgo, fmtDuration } from "../format.js";

const clock = (t) => new Date(t).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false });
const gap = (a, b) => fmtDuration((new Date(b) - new Date(a)) / 1000);

// One incident reads top to bottom: what happened, then each moment with the time it took.
export default function IncidentPage({ iid, snap, now }) {
  const i = snap?.incidents?.find((x) => x.iid === iid);
  const { data: notes } = useApi(i ? `/api/incidents/${iid}/notes` : null, 5000);
  const crumbs = <Crumbs items={[["Incidents", "#/incidents"], [`#${iid}`]]} />;
  if (!i) return <div className="page">{crumbs}<Loading error={snap?.incidents ? "not found" : null} what="this incident" /></div>;
  const open = i.state === "opened";
  const start = i.blocked_at || i.created_at;
  const steps = [
    ["failed", start, "Blocked", `${i.why}. Nothing was started.`, null],
    ["warning", i.created_at, "Reported", `Incident #${i.iid} opened in GitLab.`, gap(start, i.created_at)],
    ...(notes || []).map((n) => ["running", n.created_at, "Action taken", n.body, gap(start, n.created_at), n.author]),
    open ? ["queued", null, "Waiting for you", "Remove the image and change the credential that pushed it, then close the incident.", null]
      : ["healthy", i.closed_at, "Resolved", "Incident closed.", gap(start, i.closed_at)],
  ];
  return (
    <div className="page">
      {crumbs}
      <div><h1 className="title">Blocked: {i.what}</h1>
        <div className="row" style={{ marginTop: 8 }}><StatePill state={open ? "failed" : "healthy"}>{open ? "Open" : "Resolved"}</StatePill>
          <span className="muted grow">{open ? `${fmtAgo(start, now)}` : `Resolved in ${gap(start, i.closed_at)}`}{i.assignee ? ` · ${i.assignee}` : open ? " · no owner" : ""}</span>
          <Button as="a" href={i.web_url} target="_blank" rel="noreferrer" trailingVisual={LinkExternalIcon}>Open in GitLab</Button></div></div>
      <ol className="timeline">{steps.map(([state, t, title, text, took, who], k) => (
        <li key={k} className={`st-${state}`}><time>{t ? clock(t) : ""}</time><i />
          <div><b>{title}</b>{took ? <span className="took">after {took}{who ? ` by ${who}` : ""}</span> : null}<p>{text}</p></div></li>))}</ol>
      <details className="box"><summary>Technical details</summary>
        <dl className="facts"><dt>Workload</dt><dd>{i.workload}</dd><dt>Image</dt><dd className="mono">{i.image || "not recorded"}</dd><dt>Policy</dt><dd>{i.policy}</dd></dl>
        <pre className="pre">{i.description.replace(/^```\w*$/gm, "").trim()}</pre>
        <p className="row"><a href="#/services/kyverno/logs">Kyverno log</a><a href="#/services/app/logs">Application log</a></p></details>
    </div>
  );
}
