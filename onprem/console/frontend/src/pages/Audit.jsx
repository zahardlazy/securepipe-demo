import { Box, Loading, StateIcon, StatePill } from "../ui.jsx";
import { useApi } from "../ui.jsx";
import { fmtAgo, fmtTime } from "../format.js";

// Read only. Who used the signing key (Vault audit log) and which pushes to main the server hook refused.
// Both logs are read through Docker GET while this page is open (cached 30 s).
const WHAT = {
  signed: ["healthy", "Signed"], verified: ["healthy", "Verified"], ci_login: ["queued", "CI login"], root: ["warning", "Root token used"],
};

const utc = (iso) => (iso ? `${iso.slice(11, 19)} UTC` : "");
const When = ({ iso, now }) => <td className="nowrap" title={fmtTime(iso)}>{fmtAgo(iso, now)}<div className="small muted mono">{utc(iso)}</div></td>;
const Stat = ({ label, v, tone, title }) => <div className={`stat ${tone || ""}`} title={title}><span>{label}</span><b>{v ?? "–"}</b></div>;

// a signature made by CI happens while its pipeline runs: name that pipeline
function pipelineAt(pipes, iso) {
  const t = Date.parse(iso);
  return (pipes || []).find((p) => Date.parse(p.created_at) <= t && t <= Date.parse(p.updated_at) + 60000);
}

export default function AuditPage({ snap, now }) {
  const { data, error } = useApi("/api/audit", 30000);
  if (!data) return <div className="page"><h1 className="title">Audit</h1><Loading error={error} what="the audit logs" /></div>;
  const v = data.vault || { uses: [], refused: [] };
  const pushes = data.pushes || [];
  const count = (w) => v.uses.filter((u) => u.what === w).length;
  const refusedN = v.refused.reduce((n, r) => n + r.count, 0);
  const errs = Object.values(data.errors || {});

  return (
    <div className="page">
      <h1 className="title">Audit</h1>
      <p className="sub">Who used the signing key in Vault, and which pushes to main the server refused. Read only.</p>
      <p className="small muted">Checked {fmtAgo(data.checked_at, now)}{v.since ? ` · Vault log since ${fmtTime(v.since)}` : ""}
        {v.size ? ` · ${(v.size / 1048576).toFixed(1)} MB, rotated by up.sh past 32 MB` : ""}</p>
      {errs.length ? <div className="banner warn"><StateIcon state="warning" /><div>{errs.map((e) => <div key={e}>{e}</div>)}</div></div> : null}

      <div className="stats">
        <Stat label="Signatures" v={count("signed")} title="transit/sign on the cosign key" />
        <Stat label="CI logins" v={count("ci_login")} title="GitLab jobs that got a 15-minute Vault token" />
        <Stat label="Root token used" v={count("root")} tone={count("root") ? "warn" : ""} title="Every request made with the root token" />
        <Stat label="Refused by Vault" v={refusedN} tone={refusedN ? "bad" : ""} />
        <Stat label="Pushes refused at main" v={pushes.length} tone={pushes.length ? "bad" : ""} />
      </div>

      <Box title="Signing key, logins and root token">
        <table className="tbl"><thead><tr><th>What</th><th>Who</th><th>Client</th><th>Pipeline</th><th>When</th></tr></thead>
          <tbody>
            {v.uses.length ? v.uses.map((u, i) => {
              const [st, label] = WHAT[u.what];
              const p = u.what !== "root" ? pipelineAt(snap?.pipelines, u.time) : null;
              return <tr key={i}>
                <td className="nowrap"><span className="row"><StateIcon state={st} /><b>{label}</b></span>
                  <div className="small muted mono">{u.key ? `key ${u.key}` : u.path}</div></td>
                <td>{u.who}</td>
                <td className="small mono">{u.client}</td>
                <td>{p ? <a href={`#/pipelines/${p.id}`}>#{p.id}</a> : <span className="muted">–</span>}</td>
                <When iso={u.time} now={now} />
              </tr>;
            }) : <tr><td colSpan={5} className="muted">Nothing yet. A pipeline's sign job shows here as a CI login, then Signed.</td></tr>}
          </tbody></table>
      </Box>

      <Box title="Refused by Vault" aside={<span className="small muted">grouped: same request, reason and caller</span>}>
        <table className="tbl"><thead><tr><th>Request</th><th>Reason</th><th>Caller</th><th>Times</th><th>Last</th></tr></thead>
          <tbody>
            {v.refused.length ? v.refused.map((r, i) => <tr key={i}>
              <td className="mono small">{r.path}</td>
              <td><span className="t-danger">{r.reason}</span></td>
              <td>{r.who}<div className="small muted mono">{r.client}</div></td>
              <td title={`first ${fmtTime(r.first)}`}>{r.count}</td>
              <When iso={r.last} now={now} />
            </tr>) : <tr><td colSpan={5} className="muted">Vault refused nothing.</td></tr>}
          </tbody></table>
      </Box>

      <Box title="Pushes refused at main">
        <table className="tbl"><thead><tr><th>User</th><th>Reason</th><th>Commit</th><th>Via</th><th>When</th></tr></thead>
          <tbody>
            {pushes.length ? pushes.map((p, i) => <tr key={i}>
              <td className="nowrap"><StatePill state="failed">{p.user || "unknown"}</StatePill></td>
              <td>{p.reason}</td>
              <td className="mono small">{(p.new || "").slice(0, 8)}</td>
              <td className="small">{p.protocol}</td>
              <When iso={p.time} now={now} />
            </tr>) : <tr><td colSpan={5} className="muted">None. The hook on main records every push it refuses (unsigned commit, delete or re-create of main).</td></tr>}
          </tbody></table>
      </Box>
    </div>
  );
}
