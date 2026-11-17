import { memo } from "react";
import { Handle, Position } from "@xyflow/react";
import {
  AppWindow, Ban, BadgeCheck, Boxes, Bug, Check, CircleHelp, ClipboardList, Clock, Container, FileCheck2,
  Fingerprint, GitCommitHorizontal, GitMerge, Gauge, KeyRound, ListTree, LoaderCircle, Package, PenLine, Rocket,
  ScanLine, ScanSearch, ShieldAlert, ShieldCheck, TriangleAlert, Upload, Vault, X,
} from "lucide-react";
import { STATE_LABEL, digestStyle, fmtDuration, shortDigest } from "./format.js";

export const ICONS = {
  developer: GitCommitHorizontal, gitlab: GitMerge, gitleaks: KeyRound, semgrep: Bug, "trivy-fs": ShieldAlert,
  "quality-gate": Gauge, "defectdojo-upload": Upload, "kaniko-build": Package, "sbom-syft": ListTree, "trivy-image": ScanLine,
  "cosign-sign": PenLine, "cosign-attest": FileCheck2, "cosign-verify": BadgeCheck, "deploy-securepipe": Rocket,
  "vault-jwt-proof": Fingerprint, kyverno: ShieldCheck, app: AppWindow, harbor: Container, vault: Vault,
  defectdojo: ClipboardList, k3s: Boxes, sonarqube: ScanSearch, "harbor-scanner": ScanLine,
};

const GLYPH = {
  healthy: Check, failed: X, running: LoaderCircle, queued: Clock, warning: TriangleAlert, unknown: CircleHelp,
  not_deployed: Ban,
};

function StatusGlyph({ state }) {
  const G = GLYPH[state] || CircleHelp;
  return <G className={`glyph ${state === "running" ? "spin" : ""}`} size={15} strokeWidth={2.4} aria-hidden="true" />;
}

function handles() {
  return (
    <>
      <Handle id="l" type="target" position={Position.Left} className="fhandle" isConnectable={false} />
      <Handle id="r" type="source" position={Position.Right} className="fhandle" isConnectable={false} />
      <Handle id="t" type="target" position={Position.Top} className="fhandle" isConnectable={false} />
      <Handle id="b" type="source" position={Position.Bottom} className="fhandle" isConnectable={false} />
      <Handle id="ts" type="source" position={Position.Top} className="fhandle" isConnectable={false} />
      <Handle id="bt" type="target" position={Position.Bottom} className="fhandle" isConnectable={false} />
    </>
  );
}

function SevPills({ sev, secrets }) {
  if (!sev) return null;
  const order = [["CRITICAL", "C", "crit"], ["ERROR", "E", "crit"], ["HIGH", "H", "high"], ["WARNING", "W", "med"],
    ["MEDIUM", "M", "med"]];
  const pills = order.filter(([k]) => sev[k]).slice(0, 2);
  if (!pills.length && !secrets) return <span className="pill pill-ok">clean</span>;
  return (
    <span className="pills">
      {pills.map(([k, l, c]) => <span key={k} className={`pill pill-${c}`}>{l}{sev[k]}</span>)}
      {secrets ? <span className="pill pill-crit">S{secrets}</span> : null}
    </span>
  );
}

function secondLine(n, now) {
  const m = n.meta || {};
  if (n.kind !== "job") return <span className="sub-state">{STATE_LABEL[n.state] || n.state}</span>;
  if (m.status === "running" && m.started_at) {
    return <span className="sub-state">{fmtDuration((now - new Date(m.started_at)) / 1000)}</span>;
  }
  if (!m.in_latest && m.pipeline_id) {
    return <span className="sub-muted" title={`not part of the latest pipeline; last run in #${m.pipeline_id}`}>prev #{m.pipeline_id}</span>;
  }
  if (m.status === "success" || m.status === "failed") {
    return <span className="sub-muted">{fmtDuration(m.duration)}</span>;
  }
  return <span className="sub-muted">{m.status || STATE_LABEL[n.state]}</span>;
}

function Right({ n }) {
  const m = n.meta || {};
  if (n.digest) {
    return <span className="digest-chip" style={digestStyle(n.digest)} title={n.digest}>{shortDigest(n.digest).slice(0, 7)}</span>;
  }
  if (m.sev || m.secrets) return <SevPills sev={m.sev} secrets={m.secrets} />;
  const b = String(n.badge || "");
  if (b && !["running", "queued", "success", "not deployed"].includes(b) && !b.startsWith("last #")) {
    return <span className="card-badge">{b}</span>;
  }
  return null;
}

function CardBase({ data, selected, variant }) {
  const n = data.node;
  const Icon = ICONS[n.id] || CircleHelp;
  const cls = ["card", `card-${variant}`, `st-${n.state}`, selected ? "is-selected" : "", data.dim ? "is-dim" : "",
    data.lit ? "is-lit" : "", n.meta && n.meta.in_latest === false ? "is-stale" : ""].join(" ");
  return (
    <div className={cls} aria-label={`${n.label}: ${STATE_LABEL[n.state] || n.state}`}>
      {handles()}
      <div className="card-row">
        <Icon className="card-icon" size={16} strokeWidth={2} aria-hidden="true" />
        <span className="card-label">{n.label}</span>
        <StatusGlyph state={n.state} />
      </div>
      <div className="card-row card-row-2">
        {secondLine(n, data.now)}
        <Right n={n} />
      </div>
    </div>
  );
}

const same = (a, b) => a.selected === b.selected && a.data.key === b.data.key && a.data.dim === b.data.dim
  && a.data.lit === b.data.lit && (a.data.node.meta?.status !== "running" || a.data.now === b.data.now);

export const JobCard = memo((p) => <CardBase {...p} variant="job" />, same);
export const RailCard = memo((p) => <CardBase {...p} variant="rail" />, same);

export const StageGroup = memo(({ data }) => {
  const { label, counts, state } = data;
  return (
    <div className={`stage st-${state}`}>
      <Handle id="l" type="target" position={Position.Left} className="fhandle" isConnectable={false} />
      <Handle id="r" type="source" position={Position.Right} className="fhandle" isConnectable={false} />
      <div className="stage-head">
        <span className="stage-label">{label}</span>
        <span className="stage-count">
          {counts.running ? <b className="c-run">{counts.running} running</b> : null}
          {counts.failed ? <b className="c-fail">{counts.failed} failed</b> : null}
          {!counts.running && !counts.failed && counts.total ? `${counts.done}/${counts.total}` : null}
        </span>
      </div>
    </div>
  );
}, (a, b) => a.data.key === b.data.key);
