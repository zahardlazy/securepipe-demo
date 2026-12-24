import { LinkExternalIcon } from "@primer/octicons-react";
import { Box, Loading, StateIcon, StatePill } from "../ui.jsx";
import { useApi } from "../ui.jsx";
import { fmtAgo, fmtDuration, fmtTime } from "../format.js";

// Read only. The alert rules Prometheus checks every 30 s (onprem/monitoring/prometheus/alerts.yml), what fires now,
// and when they fired in the last 7 days. Asked only while this page is open (cached 30 s).
const STATE = { firing: ["failed", "Firing"], pending: ["warning", "Pending"], inactive: ["healthy", "OK"] };
const GRAFANA = "http://localhost:3000";
const Stat = ({ label, v, tone }) => <div className={`stat ${tone || ""}`}><span>{label}</span><b>{v ?? "–"}</b></div>;

export default function AlertsPage({ now }) {
  const { data, error } = useApi("/api/alerts", 30000);
  if (!data) return <div className="page"><h1 className="title">Alerts</h1><Loading error={error} what="the alert rules" /></div>;
  const rules = data.rules || [];
  const hist = data.history || [];
  const n = (s) => rules.reduce((k, r) => k + r.alerts.filter((a) => a.state === s).length, 0);
  const errs = Object.values(data.errors || {});

  return (
    <div className="page">
      <h1 className="title">Alerts</h1>
      <p className="sub">Conditions someone must act on. Prometheus checks them every 30 s; a rule fires when its condition holds for the time shown.</p>
      <div className="row"><span className="small muted">Checked {fmtAgo(data.checked_at, now)}</span>
        <a className="small" href={GRAFANA} target="_blank" rel="noreferrer">Open Grafana <LinkExternalIcon size={12} /></a></div>
      {errs.length ? <div className="banner warn"><StateIcon state="warning" /><div>{errs.map((e) => <div key={e}>{e}</div>)}</div></div> : null}

      <div className="stats">
        <Stat label="Firing now" v={n("firing")} tone={n("firing") ? "bad" : "ok"} />
        <Stat label="Pending" v={n("pending")} tone={n("pending") ? "warn" : ""} />
        <Stat label="Rules" v={rules.length} />
        <Stat label={`Fired in ${data.history_days || 7} days`} v={hist.length} tone={hist.length ? "warn" : ""} />
      </div>

      <Box title="Rules">
        <table className="tbl"><thead><tr><th>State</th><th>Rule</th><th>Severity</th><th>Holds for</th><th>Now</th></tr></thead>
          <tbody>
            {rules.map((r) => {
              const [st, label] = STATE[r.state] || ["unknown", r.state];
              return <tr key={r.name}>
                <td className="nowrap"><span className="row"><StateIcon state={r.health === "ok" ? st : "unknown"} /><b>{r.health === "ok" ? label : "Rule error"}</b></span></td>
                <td><b>{r.name}</b><div className="small muted">{r.description}</div>{r.last_error ? <div className="small t-danger">{r.last_error}</div> : null}</td>
                <td className="small">{r.severity}</td>
                <td className="nowrap">{fmtDuration(r.for_s)}</td>
                <td>{r.alerts.length ? r.alerts.map((a, i) => <div key={i} className="small">
                  <StatePill state={a.state === "firing" ? "failed" : "warning"}>{a.summary || a.target}</StatePill>
                  <span className="muted"> since {fmtAgo(a.since, now)}</span></div>) : <span className="muted small">nothing</span>}</td>
              </tr>;
            })}
          </tbody></table>
      </Box>

      <Box title={`Fired in the last ${data.history_days || 7} days`}>
        <table className="tbl"><thead><tr><th>Alert</th><th>Target</th><th>Started</th><th>Lasted</th></tr></thead>
          <tbody>
            {hist.length ? hist.map((h, i) => <tr key={i}>
              <td className="nowrap"><span className="row"><StateIcon state={h.ongoing ? "failed" : "skipped"} /><b>{h.name}</b></span></td>
              <td>{h.target}</td>
              <td className="nowrap" title={fmtTime(h.start)}>{fmtAgo(h.start, now)}</td>
              <td>{h.ongoing ? <StatePill state="failed">still firing</StatePill> : fmtDuration(h.lasted_s)}</td>
            </tr>) : <tr><td colSpan={4} className="muted">No alert fired.</td></tr>}
          </tbody></table>
      </Box>
    </div>
  );
}
