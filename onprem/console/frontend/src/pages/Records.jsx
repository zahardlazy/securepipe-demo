import { useState } from "react";
import { SegmentedControl, TextInput } from "@primer/react";
import { SearchIcon } from "@primer/octicons-react";
import { Box, Loading, StateIcon, StatePill } from "../ui.jsx";
import { STATE_LABEL, fmtAgo, fmtTime, shortDigest } from "../format.js";

// Harbor keys the scan by report type; there is one scanner, so take its summary
export function scanOf(img) {
  const s = img?.scan_overview && Object.values(img.scan_overview)[0];
  return s?.summary?.summary || (s?.scan_status === "Success" ? {} : null);
}

export function IncidentsPage({ snap, now, query }) {
  const [q, setQ] = useState("");
  const closed = query.get("state") === "closed";
  const all = snap?.incidents;
  if (!all) return <div className="page"><h1 className="title">Incidents</h1><Loading error={snap?.sources?.incidents?.error} what="incidents" /></div>;
  const count = (s) => all.filter((i) => i.state === s).length;
  const n = q.trim().toLowerCase();
  const rows = all.filter((i) => (i.state === "closed") === closed && (!n || `${i.iid} ${i.title} ${i.image} ${i.why} ${i.assignee}`.toLowerCase().includes(n)));
  return (
    <div className="page">
      <h1 className="title">Incidents</h1>
      <p className="sub">Images that were not allowed to run.</p>
      <div className="row">
        <SegmentedControl aria-label="State" onChange={(i) => { window.location.hash = `#/incidents${i ? "?state=closed" : ""}`; }}>
          <SegmentedControl.Button selected={!closed}>{`Open ${count("opened")}`}</SegmentedControl.Button>
          <SegmentedControl.Button selected={closed}>{`Closed ${count("closed")}`}</SegmentedControl.Button>
        </SegmentedControl>
        <TextInput className="grow" leadingVisual={SearchIcon} placeholder="Search by image, workload or reason" aria-label="Search incidents" value={q} onChange={(e) => setQ(e.target.value)} />
      </div>
      <Box pad={false}><table className="tbl"><thead><tr><th>Blocked</th><th>Reason</th><th>Owner</th><th>When</th></tr></thead><tbody>
        {rows.map((i) => (
          <tr key={i.iid}><td><span className="row nowrap"><StateIcon state={closed ? "healthy" : "failed"} label={closed ? "Closed" : "Open"} />
            <a className="strong" href={`#/incidents/${i.iid}`}>{i.what}</a><span className="muted">#{i.iid}</span></span></td>
            <td>{i.why}</td><td>{i.assignee || <span className="muted">Unassigned</span>}</td><td className="nowrap" title={fmtTime(i.blocked_at || i.created_at)}>{fmtAgo(i.blocked_at || i.created_at, now)}</td></tr>))}
      </tbody></table>{!rows.length ? <div className="box-body muted">No incidents.</div> : null}</Box>
    </div>
  );
}

const Yes = ({ v }) => <StateIcon state={v === undefined ? "unknown" : v ? "healthy" : "failed"} label={v === undefined ? "Unknown" : v ? "Yes" : "No"} />;
const Count = ({ v, tone }) => <td className={v && tone ? `t-${tone}` : undefined}>{v ?? "–"}</td>;

export function ImagesPage({ snap, byId, now }) {
  if (!snap?.images) return <div className="page"><h1 className="title">Images</h1><Loading error={snap?.sources?.harbor?.error} what="images" /></div>;
  return (
    <div className="page">
      <h1 className="title">Images</h1>
      <p className="sub">The newest {snap.images.length} images in Harbor.</p>
      <Box pad={false}><table className="tbl"><thead><tr>{["Image", "Signed", "SBOM", "Provenance", "Critical", "High", "Medium", "Low", "Pushed"].map((h) => <th key={h}>{h}</th>)}</tr></thead><tbody>
        {snap.images.map((i) => {
          const has = (k) => (i.referrers?.kinds ? k in i.referrers.kinds : undefined);
          const s = scanOf(i); const n = (k) => (s ? s[k] || 0 : null);
          return (
            <tr key={i.digest}><td><span className="row"><b>{i.tags.join(", ") || "untagged"}</b>{i.digest === byId.app?.digest ? <StatePill state="healthy">Running</StatePill> : null}</span>
              <div className="mono muted" title={i.digest}>{shortDigest(i.digest)}</div></td>
              <td><Yes v={has("signature")} /></td><td><Yes v={has("sbom")} /></td><td><Yes v={has("provenance")} /></td>
              <Count v={n("Critical")} tone="danger" /><Count v={n("High")} tone="severe" /><Count v={n("Medium")} tone="attention" /><Count v={n("Low")} />
              <td className="nowrap" title={fmtTime(i.push_time)}>{fmtAgo(i.push_time, now)}</td></tr>);
        })}
      </tbody></table></Box>
    </div>
  );
}

export function ActivityPage({ snap, now }) {
  const c = snap?.changes || [];
  const word = (s) => (STATE_LABEL[s] || s || "").toLowerCase();
  return (
    <div className="page"><h1 className="title">Activity</h1><p className="sub">Changes of state since the console started.</p>
      <Box pad={false}>{c.length ? c.map((x, i) => (
        <div className="item" key={x.time + x.id + i}><StateIcon state={x.to} /><div className="grow"><b>{x.label}</b> changed from {word(x.from)} to {word(x.to)}
          <div className="small muted">{x.error || x.summary}</div></div><span className="small muted">{fmtAgo(x.time, now)}</span></div>))
        : <div className="box-body muted">Nothing has changed yet.</div>}</Box></div>
  );
}
