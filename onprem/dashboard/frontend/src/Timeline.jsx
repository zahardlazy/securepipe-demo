import { useMemo } from "react";
import { fmtDuration, jobState } from "./format.js";

const ts = (iso) => (iso ? new Date(iso).getTime() : null);

function niceStep(totalSec) {
  for (const s of [5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]) if (totalSec / s <= 8) return s;
  return 7200;
}

// critical path over stage order (the CI uses stages + needs; GitLab's job API does not return needs):
// walk back from the job that ends last, each time to the latest-ending job that ended before it started.
function criticalPath(rows) {
  const done = rows.filter((r) => r.end != null && r.start != null);
  if (!done.length) return new Set();
  const path = new Set();
  let cur = done.reduce((a, b) => (b.end > a.end ? b : a));
  while (cur) {
    path.add(cur.id);
    const before = done.filter((r) => r.end <= cur.start + 1500 && !path.has(r.id));
    cur = before.length ? before.reduce((a, b) => (b.end > a.end ? b : a)) : null;
  }
  return path;
}

export function RunTimeline({ snap, now, selected, onPick }) {
  const p = snap?.pipeline;
  const rows = useMemo(() => {
    const out = [];
    for (const lane of snap?.swimlane || []) {
      for (const j of lane.jobs) {
        const start = ts(j.started_at);
        const end = j.status === "running" ? now : ts(j.finished_at);
        const qStart = start && j.queued_duration != null ? start - j.queued_duration * 1000 : ts(j.created_at);
        out.push({ ...j, stage: lane.stage, start, end, qStart });
      }
    }
    return out;
  }, [snap, now]);
  if (!p || !rows.length) return <div className="timeline-empty">No jobs in the latest pipeline yet.</div>;
  const t0 = Math.min(...rows.map((r) => r.qStart ?? r.start ?? Infinity).filter(Number.isFinite), ts(p.created_at));
  const t1 = Math.max(...rows.map((r) => r.end ?? r.start ?? t0), t0 + 1000);
  const span = (t1 - t0) / 1000;
  const step = niceStep(span);
  const crit = criticalPath(rows);
  const X = (t) => ((t - t0) / (t1 - t0)) * 100;
  const ticks = [];
  for (let s = 0; s <= span; s += step) ticks.push(s);
  return (
    <div className="gantt" role="table" aria-label={`Timeline of pipeline ${p.id}`}>
      <div className="gantt-head">
        <span className="gantt-title">Run #{p.id} timeline</span>
        <span className="gantt-legend">
          <i className="lg-queued" /> queued <i className="lg-crit" /> critical path
          <span className="muted"> · total {fmtDuration(p.duration ?? span)}</span>
        </span>
      </div>
      <div className="gantt-axis">
        <span />
        <div className="gantt-scale">
          {ticks.map((s) => <span key={s} style={{ left: `${(s / span) * 100}%` }}>{fmtDuration(s)}</span>)}
        </div>
      </div>
      <div className="gantt-rows">
        {rows.map((r) => {
          const st = jobState(r.status, r.allow_failure);
          return (
            <button key={r.id} type="button" role="row"
              className={`gantt-row ${selected === r.node_id ? "is-selected" : ""}`}
              onClick={() => r.node_id && onPick(r.node_id)} disabled={!r.node_id}
              title={`${r.name}: ${r.status}${r.duration ? ` · ${fmtDuration(r.duration)}` : ""}${r.queued_duration ? ` · queued ${fmtDuration(r.queued_duration)}` : ""}`}>
              <span className="gantt-name"><span className={`dot st-${st}`} />{r.name}</span>
              <span className="gantt-track">
                {ticks.map((s) => <i key={s} className="gantt-grid" style={{ left: `${(s / span) * 100}%` }} />)}
                {r.qStart && r.start ? (
                  <span className="bar-queued" style={{ left: `${X(r.qStart)}%`, width: `${Math.max(0.3, X(r.start) - X(r.qStart))}%` }} />
                ) : null}
                {r.start ? (
                  <span className={`bar st-${st} ${crit.has(r.id) ? "is-crit" : ""} ${r.status === "running" ? "is-live" : ""}`}
                    style={{ left: `${X(r.start)}%`, width: `${Math.max(0.4, X(r.end ?? r.start) - X(r.start))}%` }} />
                ) : <span className="bar-pending">{r.status}</span>}
              </span>
              <span className="gantt-dur">{r.status === "running" ? fmtDuration((now - r.start) / 1000) : r.duration != null ? fmtDuration(r.duration) : ""}</span>
            </button>
          );
        })}
      </div>
    </div>
  );
}

export function History({ runs, current }) {
  const max = Math.max(1, ...runs.map((r) => r.duration || 0));
  return (
    <div className="history" aria-label="Recent pipelines">
      <div className="gantt-head">
        <span className="gantt-title">Last {runs.length} pipelines</span>
        <span className="gantt-legend muted">height = duration</span>
      </div>
      <div className="hist-bars">
        {runs.map((r) => (
          <a key={r.id} href={r.web_url} target="_blank" rel="noreferrer"
            className={`hist-bar st-${jobState(r.status)} ${r.id === current ? "is-current" : ""}`}
            title={`#${r.id} ${r.status} · ${r.ref}${r.duration ? ` · ${fmtDuration(r.duration)}` : ""}`}>
            <span className="hist-fill" style={{ height: `${Math.max(6, ((r.duration || 0) / max) * 100)}%` }} />
            <span className="hist-id">{r.id}</span>
          </a>
        ))}
      </div>
    </div>
  );
}
