import { useState } from "react";
import { Button, SegmentedControl, TextInput, UnderlineNav } from "@primer/react";
import { GitBranchIcon, GitCommitIcon, GitMergeIcon, LinkExternalIcon, SearchIcon } from "@primer/octicons-react";
import { RunTimeline } from "../Timeline.jsx";
import LogViewer from "../LogViewer.jsx";
import { Box, Crumbs, Loading, Meta, StateIcon, StatePill, Who, refName, stateOf, statusText, useApi } from "../ui.jsx";
import { fmtAgo, fmtDuration, fmtTime, shortDigest } from "../format.js";

const FILTERS = [["", "All"], ["failed", "Failed"], ["success", "Passed"], ["running", "Running"]];
const SEV = { CRITICAL: "danger", ERROR: "danger", HIGH: "severe", WARNING: "attention", MEDIUM: "attention" };

export const Ref = ({ r }) => (
  <span className="chip mono">{/merge-requests/.test(r || "") ? <GitMergeIcon size={12} /> : <GitBranchIcon size={12} />}{refName(r)}</span>);
const GitLabButton = ({ href }) => (
  <Button as="a" href={href} target="_blank" rel="noreferrer" trailingVisual={LinkExternalIcon}>Open in GitLab</Button>);

function byStage(jobs) {
  const m = new Map();
  for (const j of jobs) { if (!m.has(j.stage)) m.set(j.stage, []); m.get(j.stage).push(j); }
  return [...m];
}

export function PipelinesPage({ now, query }) {
  const status = query.get("status") || "";
  const { data, error } = useApi(`/api/pipelines?n=50&status=${status}`, 10000);
  const [q, setQ] = useState(query.get("q") || "");
  const n = q.trim().toLowerCase();
  const rows = (data || []).filter((p) => (!n || `${p.id} ${p.title} ${refName(p.ref)} ${p.user} ${p.sha} ${p.failed_jobs.join(" ")}`.toLowerCase().includes(n)));
  return (
    <div className="page">
      <h1 className="title">Pipelines</h1>
      <div className="row">
        <SegmentedControl aria-label="Status" onChange={(i) => { window.location.hash = `#/pipelines${FILTERS[i][0] ? `?status=${FILTERS[i][0]}` : ""}`; }}>
          {FILTERS.map(([id, t]) => <SegmentedControl.Button key={id} selected={id === status}>{t}</SegmentedControl.Button>)}
        </SegmentedControl>
        <TextInput className="grow" leadingVisual={SearchIcon} placeholder="Search by commit, branch, author or failed job" aria-label="Search pipelines"
          value={q} onChange={(e) => setQ(e.target.value)} />
      </div>
      {error || !data ? <Loading error={error} what="pipelines" /> : null}
      {data ? <Box pad={false}>
        <table className="tbl"><thead><tr><th>Status</th><th>Pipeline</th><th>Created by</th><th>Stages</th><th>Duration</th><th>Started</th></tr></thead><tbody>
          {rows.map((p) => (
            <tr key={p.id}>
              <td><StatePill state={stateOf(p.status)}>{statusText(p.status)}</StatePill></td>
              <td><a className="strong" href={`#/pipelines/${p.id}`}>{p.title}</a>
                <div className="row small muted" style={{ marginTop: 4 }}>#{p.id}<Ref r={p.ref} /><span className="mono">{p.sha}</span>
                  {p.failed_jobs.length ? <span>Failed: {p.failed_jobs.join(", ")}</span> : null}</div></td>
              <td><Who name={p.user} /></td>
              <td><span className="dots">{p.stages.map((s) => (
                <span key={s.name} title={`${s.name}: ${statusText(s.status)}`}><StateIcon state={stateOf(s.status)} label={`${s.name}: ${statusText(s.status)}`} /></span>))}</span></td>
              <td className="nowrap">{p.duration != null ? fmtDuration(p.duration) : "–"}</td>
              <td className="nowrap" title={fmtTime(p.created_at)}>{fmtAgo(p.created_at, now)}</td>
            </tr>))}
        </tbody></table>
        {!rows.length ? <div className="box-body muted">No pipelines match.</div> : null}</Box> : null}
    </div>
  );
}

// Why a job stopped the pipeline, in the words of the job itself
export function Failure({ id, log }) {
  const { data: j, error } = useApi(`/api/jobs/${id}`, 10000);
  if (!j) return <Loading error={error} what="the reason" />;
  const v = (j.facts?.violations || []).map((x) => { const m = /(CVE-[\d-]+) \((.+):(.+)\)/.exec(x); return m ? `${m[1]} in ${m[2]} ${m[3]}, critical` : x; });
  const lines = j.error_excerpt || [];
  return (
    <div className="why"><div className="row"><b className="grow">Stopped at {j.name}{v.length ? `: ${v.length} ${v.length > 1 ? "findings" : "finding"} must be fixed` : ""}</b><a href={`#/jobs/${id}`}>View log</a></div>
      {v.length ? <ul>{v.map((x) => <li key={x}>{x}</li>)}</ul> : null}
      {lines.length && (log || !v.length) ? <pre className="excerpt">{lines.slice(log ? 0 : -3).join("\n")}</pre> : null}</div>
  );
}

function Graph({ stages }) {
  return (
    <Box pad={false}><div className="graph">{stages.map(([stage, jobs]) => (
      <div className={`gcol ${jobs.some((j) => j.status === "failed" && !j.allow_failure) ? "bad" : ""}`} key={stage}><h3>{stage}</h3><div className="gjobs">{[...jobs].sort((x, y) => (y.status === "failed") - (x.status === "failed")).map((j) => (
        <a key={j.id} className={j.status === "failed" ? "bad" : undefined} href={`#/jobs/${j.id}`}><StateIcon state={stateOf(j.status, j.allow_failure)} /><span className="grow ellipsis">{j.name}</span>
          <span className="small muted">{j.duration != null ? fmtDuration(j.duration) : ""}</span></a>))}</div></div>))}</div></Box>
  );
}

function Jobs({ jobs, now }) {
  return (
    <Box pad={false}><table className="tbl"><thead><tr><th>Status</th><th>Job</th><th>Stage</th><th>Queued</th><th>Duration</th><th>Finished</th></tr></thead><tbody>
      {jobs.map((j) => (
        <tr key={j.id}><td><span className="row nowrap"><StateIcon state={stateOf(j.status, j.allow_failure)} />{statusText(j.status)}</span></td>
          <td><a className="strong" href={`#/jobs/${j.id}`}>{j.name}</a></td><td>{j.stage}</td>
          <td>{j.queued_duration != null ? fmtDuration(j.queued_duration) : "–"}</td><td>{j.duration != null ? fmtDuration(j.duration) : "–"}</td>
          <td>{j.finished_at ? fmtAgo(j.finished_at, now) : "–"}</td></tr>))}
    </tbody></table></Box>
  );
}

export function PipelinePage({ id, tab = "graph", now }) {
  const { data: p, error } = useApi(`/api/pipelines/${id}`, 5000);
  const crumbs = <Crumbs items={[["Pipelines", "#/pipelines"], [`#${id}`]]} />;
  if (!p) return <div className="page">{crumbs}<Loading error={error} what={`pipeline ${id}`} /></div>;
  const failed = p.jobs.filter((j) => j.status === "failed");
  const stages = byStage(p.jobs);
  return (
    <div className="page">
      {crumbs}
      <div className="row"><h1 className="title grow">{p.title} <span className="num">#{p.id}</span></h1><GitLabButton href={p.web_url} /></div>
      <div className="row"><StatePill state={stateOf(p.status)}>{statusText(p.status)}</StatePill>
        <Who name={p.user} /><span className="muted">created {fmtAgo(p.created_at, now)}</span><Ref r={p.ref} />
        <a className="chip mono" href={p.commit_url} target="_blank" rel="noreferrer"><GitCommitIcon size={12} />{p.sha.slice(0, 8)}</a>
        <span className="muted">{p.jobs.length} jobs · {fmtDuration(p.duration)}{p.queued_duration ? ` · queued ${fmtDuration(p.queued_duration)}` : ""}</span></div>
      {tab === "graph" ? failed.filter((j) => !j.allow_failure).slice(0, 1).map((j) => <Failure key={j.id} id={j.id} />) : null}
      <UnderlineNav aria-label="Pipeline views">{[["graph", "Pipeline"], ["jobs", "Jobs"], ...(failed.length ? [["failed", "Failed jobs"]] : []), ["timeline", "Timeline"]].map(([t, l]) => (
        <UnderlineNav.Item key={t} href={`#/pipelines/${p.id}/${t}`} aria-current={tab === t ? "page" : undefined} counter={{ jobs: p.jobs.length, failed: failed.length }[t]}>{l}</UnderlineNav.Item>))}</UnderlineNav>
      {tab === "timeline" ? <Box pad={false}><RunTimeline snap={{ pipeline: p, swimlane: stages.map(([stage, jobs]) => ({ stage, jobs })) }} now={now}
        onPick={(j) => { window.location.hash = `#/jobs/${j.id}`; }} /></Box>
        : tab === "failed" ? failed.map((j) => <Failure key={j.id} id={j.id} log />) : tab === "jobs" ? <Jobs jobs={p.jobs} now={now} /> : <Graph stages={stages} />}
    </div>
  );
}

function Findings({ f }) {
  if (f.error) return <span className="muted">{f.error}</span>;
  const counts = Object.entries(f.by_severity || f.by_rule || {});
  return (
    <>
      {f.kind === "sbom" ? `${f.components} components, ${f.format} ${f.spec_version}` : `${f.total} found`}
      {counts.length ? <div className="nums nums-sm">{counts.map(([k, v]) => (
        <div key={k} className={v && SEV[k] ? `n-${SEV[k]}` : undefined}><b>{v}</b><span>{k.toLowerCase()}</span></div>))}</div> : null}
      {f.secrets?.map((s, i) => <div key={i} className="find"><span className="mono">{s.target}:{s.line}</span><div className="small muted">{s.title}, {s.severity.toLowerCase()}</div></div>)}
      {f.top?.slice(0, 8).map((v) => <div key={v.id + v.pkg} className="find"><span className="mono">{v.id}</span>
        <div className="small muted">{v.pkg} {v.installed}{v.fixed ? `, fixed in ${v.fixed}` : ", no fix yet"}</div></div>)}
    </>
  );
}

export function JobPage({ id, now }) {
  const { data: j, error } = useApi(`/api/jobs/${id}`, 5000);
  const { data: p } = useApi(j ? `/api/pipelines/${j.pipeline_id}` : null, 5000);
  if (!j) return <div className="page"><Crumbs items={[["Pipelines", "#/pipelines"], [`Job ${id}`]]} /><Loading error={error} what={`job ${id}`} /></div>;
  const noLog = ["created", "pending", "skipped", "manual"].includes(j.status);
  const f = j.facts || {};
  return (
    <div className="page page-full">
      <Crumbs items={[["Pipelines", "#/pipelines"], [`#${j.pipeline_id}`, `#/pipelines/${j.pipeline_id}`], [j.name]]} />
      <div className="row"><h1 className="title">{j.name}</h1><StatePill state={stateOf(j.status, j.allow_failure)}>{statusText(j.status)}</StatePill>
        <span className="muted grow">{j.duration != null ? `${fmtDuration(j.duration)} · ` : ""}{fmtAgo(j.finished_at || j.started_at || j.created_at, now)}</span>
        <GitLabButton href={j.web_url} /></div>
      <div className="split">
        {noLog ? <Box>This job has not run, so it has no log.</Box>
          : <LogViewer key={j.status === "running" ? "live" : "done"} url={`/api/jobs/${id}/log`} live={j.status === "running"} toError={j.status === "failed"} name={`${j.name}-${id}`} />}
        <aside><Meta rows={[
          ["Failure reason", j.failure_reason?.replaceAll("_", " ")],
          ["Gate decision", f.gate_result ? <>{f.gate_result === "PASS" ? "Passed" : `Failed, ${f.violations?.length || 0} findings must be fixed`}{f.violations?.map((v) => <div className="small" key={v}>{v}</div>)}</> : null],
          ["Findings", j.findings ? <Findings f={j.findings} /> : null],
          ["Image digest", f.image_digest ? <span className="mono" title={f.image_digest}>{shortDigest(f.image_digest)}</span> : null],
          ["Commit", <><span className="mono">{j.sha}</span> {j.title}</>],
          ["Branch", <Ref r={j.ref} />],
          ["Started by", j.user],
          ["Started", j.started_at ? fmtTime(j.started_at) : null],
          ["Queued", j.queued_duration != null ? fmtDuration(j.queued_duration) : null],
          ["Runner", j.runner],
          ["Artifacts", j.artifacts.length ? j.artifacts.map((a) => <div key={a.name + a.type}>{a.name} <span className="muted small">{Math.max(1, Math.round(a.size / 1024))} KB</span></div>) : null],
          ["Jobs in this pipeline", p ? p.jobs.map((x) => (
            <a key={x.id} className={`row joblink ${x.id === j.id ? "strong" : ""}`} href={`#/jobs/${x.id}`} aria-current={x.id === j.id ? "page" : undefined}>
              <StateIcon state={stateOf(x.status, x.allow_failure)} />{x.name}</a>)) : null],
        ]} /></aside>
      </div>
    </div>
  );
}
