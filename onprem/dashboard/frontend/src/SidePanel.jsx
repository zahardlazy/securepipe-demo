import { STATE_LABEL, SEVERITY_ORDER, digestStyle, fmtAgo, fmtDuration, fmtTime, jobState, sevClass, shortDigest }
  from "./format.js";
import { useNodeDetail } from "./live.js";

function Section({ title, children, aside }) {
  return (
    <section className="ps">
      <h3 className="ps-title">
        {title}
        {aside ? <span className="ps-aside">{aside}</span> : null}
      </h3>
      {children}
    </section>
  );
}

function Lines({ lines, tone }) {
  if (!lines?.length) return null;
  return (
    <pre className={`lines ${tone || ""}`}>
      {lines.map((l, i) => (
        <span key={i} className="line">{l}{"\n"}</span>
      ))}
    </pre>
  );
}

function SeverityBars({ counts }) {
  const entries = Object.entries(counts || {}).sort(
    (a, b) => SEVERITY_ORDER.indexOf(a[0]) - SEVERITY_ORDER.indexOf(b[0]),
  );
  const max = Math.max(1, ...entries.map(([, v]) => v));
  if (!entries.length) return <p className="muted">None reported.</p>;
  return (
    <ul className="sevbars">
      {entries.map(([k, v]) => (
        <li key={k} className={sevClass(k)}>
          <span className="sev-name">{k.toLowerCase()}</span>
          <span className="sev-track"><span className="sev-fill" style={{ width: `${(v / max) * 100}%` }} /></span>
          <span className="sev-n">{v}</span>
        </li>
      ))}
    </ul>
  );
}

function Findings({ f }) {
  if (!f) return null;
  if (f.error) return <p className="warn-text">Report unavailable: {f.error}</p>;
  return (
    <>
      {f.kind === "secrets" ? (
        <>
          <p className="kv"><b>{f.total}</b> secret finding(s) in {f.file}</p>
          {Object.keys(f.by_rule || {}).length ? <SeverityBars counts={f.by_rule} /> : null}
        </>
      ) : null}
      {f.kind === "sast" ? (
        <>
          <p className="kv"><b>{f.total}</b> results in {f.file}{f.scan_errors ? ` · ${f.scan_errors} scan errors` : ""}</p>
          <SeverityBars counts={f.by_severity} />
        </>
      ) : null}
      {f.kind === "sca" ? (
        <>
          <p className="kv"><b>{f.total}</b> vulnerabilities in {f.file} <span className="muted">({f.note})</span></p>
          <SeverityBars counts={f.by_severity} />
          {f.top?.length ? (
            <table className="tbl">
              <thead><tr><th>CVE</th><th>Package</th><th>Installed</th><th>Fixed</th></tr></thead>
              <tbody>
                {f.top.map((v) => (
                  <tr key={v.id + v.pkg} className={sevClass(v.severity)}>
                    <td className="mono">{v.id}</td><td>{v.pkg}</td><td className="mono">{v.installed}</td>
                    <td className="mono">{v.fixed || "–"}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          ) : null}
          {f.secrets?.length ? (
            <>
              <p className="kv"><b>{f.secrets.length}</b> secret(s) detected by Trivy</p>
              <ul className="plain">
                {f.secrets.map((s, i) => (
                  <li key={i} className={sevClass(s.severity)}>
                    <span className="mono">{s.target}:{s.line}</span> {s.title} <span className="muted">({s.severity})</span>
                  </li>
                ))}
              </ul>
            </>
          ) : null}
        </>
      ) : null}
      {f.kind === "sbom" ? (
        <p className="kv"><b>{f.components}</b> components · {f.format} {f.spec_version} ({f.file})</p>
      ) : null}
    </>
  );
}

function Timeline({ job, now }) {
  if (!job) return null;
  const running = job.status === "running";
  const steps = [
    { k: "Created", t: job.created_at },
    { k: "Started", t: job.started_at, note: job.queued_duration != null ? `queued ${fmtDuration(job.queued_duration)}` : null },
    {
      k: running ? "Running" : "Finished", t: running ? null : job.finished_at,
      note: running ? `${fmtDuration((now - new Date(job.started_at)) / 1000)} so far` : job.duration != null ? `took ${fmtDuration(job.duration)}` : null,
    },
  ];
  return (
    <ol className="timeline">
      {steps.map((s) => (
        <li key={s.k} className={s.t || (running && s.k === "Running") ? "done" : "todo"}>
          <span className="tl-k">{s.k}</span>
          <span className="tl-t">{s.t ? fmtTime(s.t) : running && s.k === "Running" ? "now" : "–"}</span>
          {s.note ? <span className="tl-note">{s.note}</span> : null}
        </li>
      ))}
    </ol>
  );
}

function Runs({ runs, nodeKind }) {
  if (!runs?.length) return <p className="muted">No earlier runs recorded.</p>;
  const first = runs[0];
  if ("digest" in first && "tags" in first) {
    return (
      <ul className="runs">
        {runs.map((a) => (
          <li key={a.digest}>
            <span className="digest-chip inline" style={digestStyle(a.digest)}>{shortDigest(a.digest)}</span>
            <span className="mono">{a.tags.join(", ") || "untagged"}</span>
            <span className="muted">{fmtTime(a.push_time)} · {a.accessory_count} accessories</span>
          </li>
        ))}
      </ul>
    );
  }
  if ("reason" in first) {
    return (
      <ul className="runs">
        {runs.map((e, i) => (
          <li key={i}>
            <span className={`run-dot st-${e.type === "Warning" ? "warning" : "healthy"}`} />
            <span>{e.reason}</span><span className="muted">{fmtTime(e.time)}</span>
            <div className="run-msg">{e.message}</div>
          </li>
        ))}
      </ul>
    );
  }
  return (
    <ul className="runs">
      {runs.map((r) => (
        <li key={r.id}>
          <span className={`run-dot st-${jobState(r.status, r.allow_failure)}`} />
          <a href={r.web_url} target="_blank" rel="noreferrer" className="mono">
            {nodeKind === "service" && r.pipeline_id === undefined ? `#${r.id}` : `#${r.pipeline_id ?? r.id}`}
          </a>
          <span>{r.status}</span>
          <span className="muted">{r.ref}</span>
          <span className="muted mono">{r.duration != null ? fmtDuration(r.duration) : fmtTime(r.created_at)}</span>
        </li>
      ))}
    </ul>
  );
}

function Containers({ rows }) {
  if (!rows?.length) return null;
  return (
    <table className="tbl">
      <thead><tr><th>Container</th><th>State</th><th>Health</th><th>Restarts</th></tr></thead>
      <tbody>
        {rows.map((c) => (
          <tr key={c.name} className={c.status !== "running" || c.health === "unhealthy" ? "row-bad" : ""}>
            <td className="mono">{c.name}</td><td>{c.status}</td><td>{c.health || "no check"}</td><td>{c.restarts}</td>
          </tr>
        ))}
      </tbody>
    </table>
  );
}

function ServiceFacts({ d }) {
  return (
    <>
      {d.problems?.length ? (
        <Section title="Problems">
          <ul className="plain bad">{d.problems.map((p, i) => <li key={i}>{p}</li>)}</ul>
        </Section>
      ) : null}
      {d.findings_error ? <Section title="Findings"><p className="warn-text">{d.findings_error}</p></Section> : null}
      {d.findings?.active_by_severity ? (
        <Section title="Active findings" aside={d.engagement ? `engagement ${d.engagement.name}` : null}>
          <SeverityBars counts={d.findings.active_by_severity} />
        </Section>
      ) : null}
      {d.latest_built_attached ? (
        <Section title="Latest build in Harbor">
          <div className="digest-chip inline" style={digestStyle(d.latest_built_digest)}>{shortDigest(d.latest_built_digest)}</div>
          <ul className="checks">
            {Object.entries(d.latest_built_attached).map(([k, v]) => (
              <li key={k} className={v ? "yes" : "no"}>{k} {v ? "attached" : "missing"}</li>
            ))}
          </ul>
        </Section>
      ) : null}
      {d.health?.components ? (
        <Section title="Harbor components">
          <ul className="checks">
            {d.health.components.map((c) => <li key={c.name} className={c.status === "healthy" ? "yes" : "no"}>{c.name}</li>)}
          </ul>
        </Section>
      ) : null}
      {d.transit_key ? (
        <Section title="Vault">
          <p className="kv">sealed <b>{String(d.health?.sealed)}</b> · version {d.health?.version}</p>
          <p className="kv">
            transit key <b>{d.transit_key.present ? `${d.transit_key.name} (${d.transit_key.type}, v${d.transit_key.latest_version})` : "unavailable"}</b>
            {d.transit_key.error ? <span className="warn-text"> {d.transit_key.error}</span> : null}
          </p>
        </Section>
      ) : null}
      {d.policies ? (
        <Section title="Policies">
          <table className="tbl">
            <thead><tr><th>Policy</th><th>Ready</th><th>Mode</th></tr></thead>
            <tbody>
              {d.policies.map((p) => (
                <tr key={p.name}><td className="mono">{p.name}</td><td>{p.ready}</td><td>{p.failure_actions.join(", ") || "–"}</td></tr>
              ))}
            </tbody>
          </table>
          <p className="kv">policy reports: {d.policy_reports.count} · pass {d.policy_reports.summary.pass || 0} · fail {d.policy_reports.summary.fail || 0}</p>
          {d.policy_reports.failing?.length ? (
            <ul className="plain bad">{d.policy_reports.failing.map((f, i) => <li key={i}>{f.resource}: {f.policy}/{f.rule} – {f.message}</li>)}</ul>
          ) : null}
        </Section>
      ) : null}
      {d.deployment ? (
        <Section title="Deployment">
          <p className="kv">ready <b>{d.deployment.ready}/{d.deployment.replicas}</b> · available {d.deployment.available}</p>
          <p className="kv">running digest {d.running_digests.map((x) => (
            <span key={x} className="digest-chip inline" style={digestStyle(x)}>{shortDigest(x)}</span>))}
          </p>
          <p className="kv">last green main build {d.expected_digest ? (
            <span className="digest-chip inline" style={digestStyle(d.expected_digest)}>{shortDigest(d.expected_digest)}</span>) : "unknown"}
            {d.expected_from_pipeline ? <span className="muted"> #{d.expected_from_pipeline}</span> : null}
            {" "}{d.digest_match === true ? <b className="ok-text">match</b> : d.digest_match === false ? <b className="bad-text">mismatch</b> : null}
          </p>
        </Section>
      ) : null}
      {d.pods?.length && !d.deployment ? (
        <Section title="Pods">
          <ul className="plain">{d.pods.map((p) => <li key={p.name} className={p.ready ? "" : "bad"}><span className="mono">{p.name}</span> {p.phase} ready={String(p.ready)} restarts={p.restarts}</li>)}</ul>
        </Section>
      ) : null}
      {d.nodes ? (
        <Section title="Nodes">
          <ul className="plain">{d.nodes.map((n) => <li key={n.name}><span className="mono">{n.name}</span> Ready={n.ready} {n.kubelet}</li>)}</ul>
        </Section>
      ) : null}
      {d.runners ? (
        <Section title="Runners">
          <ul className="plain">{d.runners.map((r) => <li key={r.id} className={r.online ? "" : "bad"}>#{r.id} {r.description || "runner"} · {r.status}</li>)}</ul>
        </Section>
      ) : null}
      {d.commit ? (
        <Section title="Latest change">
          <p className="kv"><a href={d.commit.web_url} target="_blank" rel="noreferrer" className="mono">{d.commit.short_id}</a> {d.commit.title}</p>
          <p className="kv muted">{d.commit.author_name} · {fmtTime(d.commit.authored_date)}</p>
          {d.merge_request ? (
            <p className="kv"><a href={d.merge_request.web_url} target="_blank" rel="noreferrer">MR !{d.merge_request.iid}</a> {d.merge_request.title} <span className="muted">({d.merge_request.state}, by {d.merge_request.author})</span></p>
          ) : null}
        </Section>
      ) : null}
      {d.containers?.length ? <Section title="Containers"><Containers rows={d.containers} /></Section> : null}
      {d.events?.length ? (
        <Section title="Namespace events">
          <Runs runs={d.events} />
        </Section>
      ) : null}
    </>
  );
}

export function ActivityPanel({ changes, now, onClose, onPick }) {
  return (
    <aside className="panel" aria-label="Recent state changes">
      <div className="panel-head">
        <div>
          <p className="panel-kind">since the collector started</p>
          <h2 className="panel-title">Recent state changes</h2>
        </div>
        <button type="button" className="panel-close" onClick={onClose} aria-label="Close activity">Close</button>
      </div>
      {!changes.length ? <p className="muted">No state changes yet. They appear here as soon as a node moves.</p> : null}
      <ul className="runs activity">
        {changes.map((c, i) => (
          <li key={`${c.time}-${c.id}-${i}`}>
            <span className={`run-dot st-${c.to}`} />
            <button type="button" className="linklike" onClick={() => onPick(c.id)}>{c.label}</button>
            <span className="muted">{STATE_LABEL[c.from] || c.from} →</span>
            <b className={`st-${c.to} st-text`}>{STATE_LABEL[c.to] || c.to}</b>
            <span className="muted mono">{fmtAgo(c.time, now)}</span>
            <div className="run-msg">{c.error || c.summary}</div>
          </li>
        ))}
      </ul>
    </aside>
  );
}

export default function SidePanel({ id, light, version, now, onClose }) {
  const { detail, error } = useNodeDetail(id, version);
  const n = detail && detail.id === id ? detail : null;
  const head = n || light;
  if (!head) return null;
  const d = n?.details || {};
  const job = d.job;
  return (
    <aside className={`panel st-${head.state}`} aria-label={`${head.label} details`}>
      <div className="panel-head">
        <div>
          <p className="panel-kind">{head.kind === "job" ? `CI job · stage ${head.stage}` : head.kind}</p>
          <h2 className="panel-title">{head.label}</h2>
        </div>
        <button type="button" className="panel-close" onClick={onClose} aria-label="Close details">Close</button>
      </div>
      <p className="panel-state"><span className="state-pill">{STATE_LABEL[head.state] || head.state}</span>{head.summary}</p>
      {head.error ? <p className="bad-text">Data source error: {head.error}</p> : null}
      {error ? <p className="bad-text">Could not load details: {error}</p> : null}
      {!n && !error ? <p className="muted">Loading details…</p> : null}
      {n ? (
        <div className="panel-body">
          {head.digest ? (
            <Section title="Image digest">
              <div className="digest-chip big" style={digestStyle(head.digest)} title={head.digest}>{head.digest}</div>
              {d.digest_source ? <p className="muted">{d.digest_source}</p> : null}
            </Section>
          ) : null}
          {job ? (
            <Section title="Stage timeline" aside={
              <a href={job.web_url} target="_blank" rel="noreferrer">Open job log in GitLab</a>}>
              {!d.in_latest_pipeline ? <p className="warn-text">Not part of the latest pipeline; showing its last run (#{job.pipeline_id}, {job.ref}).</p> : null}
              <Timeline job={job} now={now} />
              {job.runner ? <p className="muted">runner {job.runner}</p> : null}
            </Section>
          ) : null}
          {d.now_running?.length ? (
            <Section title="Running now" aside="live job log, last lines">
              <Lines lines={d.now_running} tone="live" />
            </Section>
          ) : null}
          {d.facts?.gate_line ? (
            <Section title="Gate decision">
              <p className={d.facts.gate_result === "PASS" ? "ok-text" : "bad-text"}>{d.facts.gate_line}</p>
              {d.facts.violations?.length ? <ul className="plain bad">{d.facts.violations.map((v) => <li key={v}>{v}</li>)}</ul> : null}
            </Section>
          ) : null}
          {d.findings ? <Section title="Findings"><Findings f={d.findings} /></Section> : null}
          {d.error_excerpt?.length ? (
            <Section title="Last error" aside={job ? <a href={job.web_url} target="_blank" rel="noreferrer">Full log</a> : null}>
              <Lines lines={d.error_excerpt} tone="err" />
            </Section>
          ) : null}
          {d.trace_error ? <p className="warn-text">Job log unavailable: {d.trace_error}</p> : null}
          {job && d.trace_tail?.length && !d.now_running?.length ? (
            <details className="ps">
              <summary className="ps-title">Log tail ({d.trace_lines} lines total)</summary>
              <Lines lines={d.trace_tail} />
            </details>
          ) : null}
          <ServiceFacts d={d} />
          <Section title={head.id === "kyverno" ? "Recent policy events" : head.id === "harbor" ? "Last 10 artifacts" : head.id === "gitlab" ? "Last 10 pipelines" : "Last 10 runs"}>
            <Runs runs={d.runs} nodeKind={head.kind} />
          </Section>
          <p className="muted foot">Last event {head.last_event ? `${fmtTime(head.last_event)} (${fmtAgo(head.last_event, now)})` : "unknown"}</p>
        </div>
      ) : null}
    </aside>
  );
}
