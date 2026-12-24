import { SegmentedControl } from "@primer/react";
import { LinkExternalIcon } from "@primer/octicons-react";
import { Box, Loading, StateIcon, StatePill } from "../ui.jsx";
import { useApi } from "../ui.jsx";
import { fmtAgo, fmtDuration, fmtTime, shortDigest } from "../format.js";

// Read only: what the ECS admission hook decided and how each deployment ended. The backend asks AWS only while
// this page is open (cached 60 s), with a user that can read and nothing else (onprem/aws/console-reader).
const WINDOWS = [[1, "24 hours"], [7, "7 days"], [30, "30 days"]];
const SERVICE = { running: ["healthy", "Running"], starting: ["running", "Starting"], asleep: ["not_deployed", "Asleep"], missing: ["unknown", "Not created"] };
const DEPLOY = { SUCCESSFUL: ["healthy", "Started"], ROLLBACK_SUCCESSFUL: ["failed", "Rolled back"], ROLLBACK_FAILED: ["failed", "Rollback failed"],
  IN_PROGRESS: ["running", "In progress"], PENDING: ["queued", "Pending"], STOPPED: ["skipped", "Stopped"], STOP_REQUESTED: ["skipped", "Stopping"] };

const utc = (iso) => (iso ? `${iso.slice(0, 10)} ${iso.slice(11, 19)} UTC` : "");
const When = ({ iso, now }) => <td className="nowrap" title={`${fmtTime(iso)} · ${utc(iso)}`}>{fmtAgo(iso, now)}<div className="small muted mono">{utc(iso).slice(11)}</div></td>;

function Stat({ label, v, tone, title }) {
  return <div className={`stat ${tone || ""}`} title={title}><span>{label}</span><b>{v ?? "–"}</b></div>;
}

// the same digest in Harbor means AWS runs exactly the image the lab built and signed
function Image({ digest, name, lab }) {
  if (!digest) return <span className="muted">{name || "Unknown image"}</span>;
  return <span className="row nowrap"><span className="mono" title={digest}>{shortDigest(digest)}</span>
    {lab ? <a href="#/images" title="Harbor has this exact digest: built and signed by the lab pipeline"><StatePill state="healthy">Built in the lab</StatePill></a> : null}</span>;
}

export default function AwsPage({ snap, now, query }) {
  const days = Number(query.get("days")) || 1;
  const show = query.get("show") || "all";
  const { data, error } = useApi(`/api/aws?days=${days}`, 60000);
  const lab = new Set((snap?.images || []).map((i) => i.digest));
  const go = (d, s) => { window.location.hash = `#/aws?days=${d}${s !== "all" ? `&show=${s}` : ""}`; };

  const head = (
    <>
      <h1 className="title">AWS</h1>
      <p className="sub">The same signed image on Amazon ECS in Sydney. Before ECS starts a new version, a hook checks its signature, SBOM and provenance. Read only.</p>
      <div className="row">
        <SegmentedControl aria-label="Time window" onChange={(i) => go(WINDOWS[i][0], show)}>
          {WINDOWS.map(([d, t]) => <SegmentedControl.Button key={d} selected={d === days}>{t}</SegmentedControl.Button>)}
        </SegmentedControl>
        <span className="grow" />
        {data ? <span className="small muted">Checked {fmtAgo(data.checked_at, now)} · the hook log is kept {data.kept_days} days</span> : null}
        {data ? <a className="small row" href={data.cloudwatch_url} target="_blank" rel="noreferrer">Open in CloudWatch <LinkExternalIcon size={12} /></a> : null}
      </div>
    </>
  );
  if (!data) return <div className="page">{head}<Loading error={error} what="AWS" /></div>;

  const dec = data.decisions || [];
  const allowed = dec.filter((d) => d.decision === "ALLOW").length;
  const denied = dec.length - allowed;
  const rows = dec.filter((d) => show === "all" || (show === "denied") === (d.decision === "DENY"));
  const [svcState, svcLabel] = SERVICE[data.service?.state] || ["unknown", "Unknown"];
  // the same cause (no key, no internet) fails every part: say it once, with the parts it hit
  const errs = Object.entries(Object.entries(data.errors || {}).reduce((m, [part, msg]) => ({ ...m, [msg]: [...(m[msg] || []), part] }), {}));

  return (
    <div className="page">
      {head}
      {errs.length ? <div className="banner warn"><StateIcon state="warning" /><div>{errs.map(([msg, parts]) => <div key={msg}>{msg}{parts.length < 3 ? <span className="muted"> ({parts.join(", ")})</span> : null}</div>)}</div></div> : null}

      <div className="stats">
        <div className="stat" title={data.service ? `${data.service_name}: ${data.service.running ?? 0} of ${data.service.desired ?? 0} tasks running` : ""}>
          <span>Service now</span><b className="row"><StateIcon state={svcState} size={20} />{svcLabel}</b></div>
        <Stat label="Allowed by the hook" v={data.decisions ? allowed : null} />
        <Stat label="Denied by the hook" v={data.decisions ? denied : null} tone={denied ? "bad" : ""} />
        <Stat label="Deployments" v={data.deployments?.length} />
        <Stat label="Rolled back" v={data.deployments ? data.deployments.filter((d) => d.status?.startsWith("ROLLBACK")).length : null} />
        <Stat label="Last decision" v={dec[0] ? fmtAgo(dec[0].time, now) : null} title={dec[0] ? utc(dec[0].time) : ""} />
      </div>

      <Box pad={false} title="Admission decisions" aside={
        <SegmentedControl aria-label="Decision" size="small" onChange={(i) => go(days, ["all", "allowed", "denied"][i])}>
          <SegmentedControl.Button selected={show === "all"}>{`All ${dec.length}`}</SegmentedControl.Button>
          <SegmentedControl.Button selected={show === "allowed"}>{`Allowed ${allowed}`}</SegmentedControl.Button>
          <SegmentedControl.Button selected={show === "denied"}>{`Denied ${denied}`}</SegmentedControl.Button>
        </SegmentedControl>}>
        <table className="tbl"><thead><tr><th>Decision</th><th>Image</th><th>Reason</th><th>When</th></tr></thead><tbody>
          {rows.map((d) => (
            <tr key={d.time + d.decision}>
              <td><span className="row nowrap"><StateIcon state={d.decision === "ALLOW" ? "healthy" : "failed"} label={d.decision} />
                <b className={d.decision === "ALLOW" ? "" : "t-danger"}>{d.decision === "ALLOW" ? "Allowed" : "Denied"}</b></span></td>
              <td><Image digest={d.digest} name={d.image} lab={lab.has(d.digest)} /></td>
              <td>{d.reason}</td><When iso={d.time} now={now} /></tr>))}
        </tbody></table>
        {!rows.length ? <div className="box-body muted">{data.decisions ? `No decision in the last ${WINDOWS.find(([d]) => d === days)?.[1]}.` : "Not available."}</div> : null}
      </Box>

      <Box pad={false} title="ECS deployments">
        <table className="tbl"><thead><tr><th>Result</th><th>Image</th><th>Took</th><th>Started</th></tr></thead><tbody>
          {(data.deployments || []).map((d) => {
            const [st, label] = DEPLOY[d.status] || ["unknown", d.status];
            const took = d.finished && d.time ? (new Date(d.finished) - new Date(d.time)) / 1000 : null;
            return (
              <tr key={d.time}>
                <td><span className="row nowrap"><StateIcon state={st} label={label} /><b>{label}</b></span>
                  {d.status?.startsWith("ROLLBACK") ? <div className="small muted">The hook refused the image: it never started, the previous version kept running.</div> : null}</td>
                <td><Image digest={d.digest} lab={lab.has(d.digest)} /></td>
                <td className="nowrap">{took === null ? "–" : fmtDuration(took)}</td><When iso={d.time} now={now} /></tr>);
          })}
        </tbody></table>
        {!(data.deployments || []).length ? <div className="box-body muted">{data.deployments ? "No deployment in this window." : "Not available."}</div> : null}
      </Box>
    </div>
  );
}
