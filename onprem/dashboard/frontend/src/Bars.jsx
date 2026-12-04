import { useMemo } from "react";
import { STATE_LABEL, fmtAgo, fmtDuration, jobState } from "./format.js";

export function TopBar({ snap, conn, now, skew, onActivity }) {
  const p = snap?.pipeline;
  const overall = snap?.overall;
  const sources = snap ? Object.entries(snap.sources) : [];
  return (
    <header className="topbar">
      <div className="brand">
        <span className="brand-name">SecurePipe</span>
        <span className="brand-sub">Flow Monitor</span>
      </div>
      <button
        type="button"
        className={`overall st-${overall?.state || "unknown"}`}
        title={(overall?.reasons?.length ? overall.reasons.join("\n") : "All services healthy") + "\nClick for recent state changes"}
        onClick={onActivity}
      >
        <span className="overall-dot" aria-hidden="true" />
        <span className="overall-text">
          Lab {STATE_LABEL[overall?.state] ? STATE_LABEL[overall.state].toLowerCase() : "unknown"}
        </span>
        {overall?.reasons?.length ? <span className="overall-count">{overall.reasons.length} issue(s)</span> : null}
      </button>
      {p ? (
        <a className={`pipe st-${jobState(p.status)}`} href={p.web_url} target="_blank" rel="noreferrer">
          <span className="pipe-id">#{p.id}</span>
          <span className="pipe-status">{p.status}</span>
          <span className="pipe-ref">{p.merge_request ? `MR !${p.merge_request.iid}` : p.ref}</span>
          <span className="pipe-meta">
            {p.duration ? fmtDuration(p.duration) : p.started_at ? fmtDuration((now - new Date(p.started_at)) / 1000) : ""}
            {" · "}
            {fmtAgo(p.created_at, now)}
          </span>
        </a>
      ) : (
        <span className="pipe st-unknown">no pipeline data</span>
      )}
      {Math.abs(skew) > 10000 ? (
        <span className="skew" title="Times shown are corrected to this PC's clock">
          WSL clock {Math.round(Math.abs(skew) / 1000)}s {skew > 0 ? "ahead of" : "behind"} this PC · corrected
        </span>
      ) : null}
      <div className="spacer" />
      <ul className="sources" aria-label="Data sources">
        {sources.map(([name, s]) => (
          <li
            key={name}
            className={`src ${s.ok === true ? "ok" : s.ok === false ? "down" : "wait"}`}
            title={
              s.ok
                ? `${name}: ok · ${s.latency_ms} ms · every ${s.interval_s}s · last ${s.last_success}`
                : `${name}: ${s.error || "not polled yet"}${s.last_success ? `\nlast success ${s.last_success}` : ""}`
            }
          >
            <span className="src-dot" aria-hidden="true" />
            {name}
          </li>
        ))}
      </ul>
      <div className={`conn conn-${conn.replace(" ", "-")}`} title="Browser connection to the collector (SSE)">
        <span className="conn-dot" aria-hidden="true" />
        {conn}
        <span className="conn-time">{snap ? `data ${fmtAgo(snap.generated_at, now)}` : ""}</span>
      </div>
    </header>
  );
}

export function Swimlane({ snap, now, selected, onPick }) {
  const lanes = snap?.swimlane || [];
  const p = snap?.pipeline;
  const total = useMemo(() => lanes.reduce((a, l) => a + l.jobs.length, 0), [lanes]);
  return (
    <footer className="swimlane" aria-label="Latest pipeline stages">
      <div className="lane-head">
        <span className="lane-title">Pipeline {p ? `#${p.id}` : ""}</span>
        <span className="lane-sub">
          {p ? `${p.source === "merge_request_event" ? "merge request" : p.source} · ${p.ref}` : "no data"} · {total} jobs
        </span>
      </div>
      <ol className="lane-stages">
        {lanes.map((lane) => (
          <li key={lane.stage} className="lane-stage">
            <span className="lane-stage-name">{lane.stage}</span>
            <div className="lane-jobs">
              {lane.jobs.map((j) => {
                const st = jobState(j.status, j.allow_failure);
                const dur = j.status === "running" && j.started_at
                  ? fmtDuration((now - new Date(j.started_at)) / 1000)
                  : j.duration != null ? fmtDuration(j.duration) : j.status;
                return (
                  <button
                    key={j.id}
                    type="button"
                    className={`lane-job st-${st} ${selected === j.node_id ? "is-selected" : ""}`}
                    onClick={() => j.node_id && onPick(j.node_id)}
                    disabled={!j.node_id}
                    title={`${j.name}: ${j.status}${j.failure_reason ? ` (${j.failure_reason})` : ""}`}
                  >
                    <span className="lane-job-dot" aria-hidden="true" />
                    <span className="lane-job-name">{j.name}</span>
                    <span className="lane-job-dur">{dur}</span>
                  </button>
                );
              })}
            </div>
          </li>
        ))}
      </ol>
    </footer>
  );
}
