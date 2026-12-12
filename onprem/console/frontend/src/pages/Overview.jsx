import { CheckIcon, DashIcon, GitCommitIcon, XIcon } from "@primer/octicons-react";
import { Box, Loading, StateIcon, StatePill, Who, refName, stateOf, statusText, useApi } from "../ui.jsx";
import { fmtAgo, fmtDuration } from "../format.js";
import { Failure, Ref } from "./Pipelines.jsx";
import { scanOf } from "./Records.jsx";

export const SERVICES = ["gitlab", "harbor", "vault", "k3s", "kyverno", "defectdojo", "sonarqube-server", "harbor-scanner", "app"];
const STAGES = [["Source", ["commit-signature"]], ["Scan", ["gitleaks", "semgrep", "trivy-fs", "sonarqube"]], ["Gate", ["quality-gate", "defectdojo-upload"]],
  ["Build", ["kaniko-build", "sbom-syft", "trivy-image"]], ["Sign", ["cosign-sign", "cosign-attest", "cosign-verify"]], ["Deploy", ["deploy-securepipe", "vault-jwt-proof"]]];

function worstOf(jobs) {
  const s = jobs.map((j) => stateOf(j.status, j.allow_failure));
  return ["failed", "running", "warning", "queued", "healthy", "skipped"].find((x) => s.includes(x)) || "unknown";
}

// What was sent last: who, what, how far it got, and why it stopped
function Latest({ snap, jobs, byId, now }) {
  const p = snap.pipeline;
  const failed = jobs.find((j) => j.status === "failed" && !j.allow_failure);
  const running = jobs.filter((j) => j.status === "running");
  const job = (n) => jobs.find((j) => j.name === n);
  return (
    <Box title="Latest pipeline" aside={<a className="small" href="#/pipelines">View all</a>}>
      <div className="hero">
        <div><div className="row"><StatePill state={stateOf(p.status)}>{statusText(p.status)}</StatePill>
          <a className="hero-t grow ellipsis" href={`#/pipelines/${p.id}`}>{p.commit?.title || `#${p.id}`}</a></div>
          <div className="row muted" style={{ marginTop: 8 }}><Who name={p.user} /><span>#{p.id}</span><Ref r={p.ref} />
            <span className="chip mono"><GitCommitIcon size={12} />{p.commit?.short_id}</span>
            <span>started {fmtAgo(p.created_at, now)}{p.duration ? `, took ${fmtDuration(p.duration)}` : ""}</span>
            {running.length ? <span>· running {running.map((j) => j.name).join(", ")}</span> : null}</div></div>
        <div className="stages">
          {STAGES.map(([label, names]) => {
            const js = names.map(job).filter(Boolean);
            const first = js.find((j) => j.status === "failed") || js.find((j) => j.status === "running");
            return (
              <a key={label} href={first ? `#/jobs/${first.id}` : `#/pipelines/${p.id}`}>
                <StateIcon state={js.length ? worstOf(js) : "skipped"} size={24} label={js.length ? undefined : "Not in this run"} /><b>{label}</b>
                <span className="stage-sub">{js.length ? fmtDuration(js.reduce((t, j) => t + (j.duration || 0), 0)) : "Skipped"}</span></a>);
          })}
          {(() => {
            // Live belongs to this run only when this run deployed; otherwise the old version is still serving
            const dep = job("deploy-securepipe");
            const mine = dep && dep.status === "success";
            const waiting = !mine && ["running", "pending", "created"].includes(p.status);
            return (
              <a href="#/services/app" className="stage-live">
                <StateIcon state={mine ? byId.app?.state : waiting ? "queued" : "skipped"} size={24} label={mine ? undefined : "Not updated by this run"} /><b>Live</b>
                <span className="stage-sub">{mine ? byId.app?.badge : waiting ? "Waiting for deploy" : `Old version kept · ${byId.app?.badge || ""}`}</span></a>);
          })()}
        </div>
        {failed ? <Failure id={failed.id} /> : null}
      </div>
    </Box>
  );
}

function Recent({ now }) {
  const { data, error } = useApi("/api/pipelines?n=6&status=", 10000);
  return (
    <Box pad={false} title="Recent pipelines" aside={<a className="small" href="#/pipelines?status=failed">View failed</a>}>
      {!data ? <div className="box-body"><Loading error={error} what="pipelines" /></div> : data.slice(1, 6).map((p) => (
        <a key={p.id} className="item" href={`#/pipelines/${p.id}`}><StateIcon state={stateOf(p.status)} label={statusText(p.status)} />
          <div className="grow"><div className="it-title ellipsis">{p.title}</div>
            <div className="small muted ellipsis">#{p.id} · {p.user} · {p.failed_jobs.length ? `failed at ${p.failed_jobs.join(", ")}` : refName(p.ref)}</div></div>
          <span className="small muted nowrap">{fmtAgo(p.created_at, now)}</span></a>))}</Box>
  );
}

function Stat({ label, v, tone, href, title }) {
  const T = href ? "a" : "div";
  return <T className={`stat ${tone || ""}`} href={href} title={title}><span>{label}</span><b>{v ?? "–"}</b></T>;
}

// one run that hung for an hour must not flatten the others: cut the scale and say so
function Durations({ runs }) {
  const sorted = runs.map((r) => r.duration || 0).sort((x, y) => x - y);
  const longest = sorted[sorted.length - 1] || 60;
  const step = [60, 120, 180, 300, 600, 900, 1800].find((s) => s * 4 >= Math.min(longest, 2 * (sorted[Math.floor(sorted.length * 0.8)] || 60))) || 3600;
  const cap = step * 4; const ticks = [0, 1, 2, 3, 4];
  const tone = (r) => { const s = stateOf(r.status); return s === "skipped" ? "queued" : s; };
  const used = [["healthy", "Passed"], ["failed", "Failed"], ["running", "Running"], ["queued", "Skipped"]].filter(([s]) => runs.some((r) => tone(r) === s));
  return (
    <Box title={`Duration of the last ${runs.length} pipelines`} aside={<span className="legend">{used.map(([s, t]) => <span key={s}><i className={`st-${s}`} />{t}</span>)}</span>}>
      <div className="chart"><div className="ys">{ticks.map((t) => <span key={t} style={{ bottom: `${t * 25}%` }}>{t ? `${(t * step) / 60}m` : "0"}</span>)}</div>
        <div className="plot">{ticks.map((t) => <hr key={t} style={{ bottom: `${t * 25}%` }} />)}
          {runs.map((r) => <a key={r.id} href={`#/pipelines/${r.id}`} aria-label={`Pipeline ${r.id}, ${statusText(r.status)}, ${fmtDuration(r.duration)}`}>
            <i className={`st-${tone(r)}`} style={{ height: `${Math.min(1, (r.duration || 0) / cap) * 100}%` }} />
            <span className="tip"><b>#{r.id}</b> {statusText(r.status)}<br />{refName(r.ref)} · {fmtDuration(r.duration)}</span></a>)}</div></div>
      {longest > cap ? <div className="small muted" style={{ marginTop: 8 }}>The scale stops at {fmtDuration(cap)}. The longest run took {fmtDuration(longest)}.</div> : null}</Box>
  );
}

export default function Overview({ snap, byId, now }) {
  if (!snap) return <div className="page"><h1 className="title">Overview</h1><Loading what="the current state" /></div>;
  const jobs = snap.swimlane.flatMap((l) => l.jobs);
  const jobHref = (n) => { const j = jobs.find((x) => x.name === n); return j ? `#/jobs/${j.id}` : undefined; };
  const { security: sec, delivery: d, pipelines: { runs } } = snap.kpis;
  const sc = sec.supply_chain; const a = sc.attached || {};
  const incidents = (snap.incidents || []).filter((i) => i.state === "opened");
  const scan = scanOf(snap.images?.find((i) => i.digest === byId.app?.digest));
  const checks = [["Image signed", a.signature], ["SBOM attached", a.sbom], ["Provenance attached", a.provenance],
    ["Only signed images may run", sc.policies ? sc.enforce === sc.policies : null], ["Running image is the latest build", sc.running_matches_build]];
  const found = [["Leaked secrets", sec.gitleaks.total, "gitleaks"], ["Secrets in files", sec.trivy.secrets, "trivy-fs"], ["Code errors", sec.semgrep.by_severity?.ERROR || 0, "semgrep"]];
  return (
    <div className="page">
      <h1 className="title">Overview</h1>
      {snap.pipeline ? <Latest snap={snap} jobs={jobs} byId={byId} now={now} /> : null}

      <div className="grid2">
        <Box pad={false} title={<>Open incidents {incidents.length ? <span className="count hot">{incidents.length}</span> : null}</>} aside={<a className="small" href="#/incidents">View all</a>}>
          {incidents.length ? incidents.slice(0, 5).map((i) => (
            <a key={i.iid} className="item" href={`#/incidents/${i.iid}`}><StateIcon state="failed" label="Open" />
              <div className="grow"><div className="it-title ellipsis">{i.what} was blocked</div><div className="small muted ellipsis">#{i.iid} · {i.why}</div></div>
              <span className="small muted nowrap">{fmtAgo(i.blocked_at || i.created_at, now)}</span></a>))
            : <div className="item muted"><StateIcon state="healthy" />Nothing was blocked and left open.</div>}</Box>
        <Recent now={now} />
      </div>

      <div className="stats">
        <Stat label="Critical in running image" v={scan ? scan.Critical || 0 : null} tone={scan && (scan.Critical ? "bad" : "ok")} href="#/images" />
        <Stat label="High in running image" v={scan ? scan.High || 0 : null} tone={scan?.High ? "warn" : ""} href="#/images" />
        <Stat label="Deployments, 30 days" v={d.deployment_frequency?.d30} title={d.deployment_frequency?.definition} />
        <Stat label="Commit to live, median" v={d.lead_time ? fmtDuration(d.lead_time.p50_s) : null} title={d.lead_time?.definition} />
        <Stat label="Failed releases" v={d.change_fail_rate?.rate == null ? null : `${Math.round(d.change_fail_rate.rate * 100)}%`} title={d.change_fail_rate?.definition} />
        <Stat label="Time to recover, median" v={d.recovery_time ? fmtDuration(d.recovery_time.p50_s) : null} title={d.recovery_time?.definition} />
      </div>

      <div className="wide2">
        <Durations runs={runs} />
        <Box title="Supply chain" aside={<a className="small" href="#/images">View images</a>}>
          <ul className="checks">{checks.map(([t, v]) => (
            <li key={t}><span className={`st-ic st-${v === true ? "healthy" : v === false ? "failed" : "unknown"}`}>
              {v === true ? <CheckIcon /> : v === false ? <XIcon /> : <DashIcon />}</span>{t}{v === false ? ": no" : v == null ? ": unknown" : ""}</li>))}</ul>
          <h3 className="h3">Source code scans</h3>
          {found.map(([t, v, j]) => <a key={t} className="row joblink" href={jobHref(j)}><span className="grow">{t}</span><b>{v ?? "–"}</b></a>)}
        </Box>
      </div>

      <Box pad={false} title="Services" aside={<a className="small" href="#/services">View all</a>}>
        <div className="svc">{SERVICES.map((id) => byId[id]).filter(Boolean).map((n) => (
          <a key={n.id} className="item" href={`#/services/${n.id}`}><StateIcon state={n.state} /><div className="grow"><div className="it-title">{n.label}</div>
            {["failed", "warning"].includes(n.state) ? <div className="small muted">{n.details?.problems?.[0] || n.summary}</div> : null}</div></a>))}</div></Box>
    </div>
  );
}
