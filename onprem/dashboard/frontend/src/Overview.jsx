import { AppWindow, BadgeCheck, Check, Circle, Clock, GitCommitHorizontal, Gauge, LoaderCircle, Minus, Package, Rocket,
  ScanSearch, TriangleAlert, X } from "lucide-react";
import { digestStyle, fmtAgo, fmtDuration, jobState, shortDigest } from "./format.js";

export const STEPS = [
  { id: "code", label: "Code", icon: GitCommitHorizontal, members: ["developer", "gitlab"] },
  { id: "scan", label: "Scan", icon: ScanSearch, members: ["gitleaks", "semgrep", "trivy-fs"] },
  { id: "gate", label: "Gate", icon: Gauge, members: ["quality-gate", "defectdojo-upload"] },
  { id: "build", label: "Build", icon: Package, members: ["kaniko-build", "sbom-syft", "trivy-image"] },
  { id: "sign", label: "Sign", icon: BadgeCheck, members: ["cosign-sign", "cosign-attest", "cosign-verify"] },
  { id: "deploy", label: "Deploy", icon: Rocket, members: ["deploy-securepipe", "vault-jwt-proof"] },
  { id: "live", label: "Live", icon: AppWindow, members: ["app", "kyverno"] },
];

const SERVICES = [
  ["gitlab", "GitLab"], ["harbor", "Registry"], ["vault", "Vault"], ["k3s", "Cluster"], ["kyverno", "Policies"],
  ["defectdojo", "Findings DB"],
];

const ts = (iso) => (iso ? new Date(iso).getTime() : null);

export function stepInfo(step, byId, snap, now) {
  const p = snap?.pipeline;
  if (step.id === "code") {
    const dev = byId.developer;
    return { state: p ? "done" : "unknown", sub: dev?.badge || "–" };
  }
  if (step.id === "live") {
    const app = byId.app;
    const st = app?.state === "healthy" ? "done" : app?.state === "running" ? "running" : app?.state === "failed" ? "failed" : app?.state === "warning" ? "warn" : "unknown";
    return { state: st, sub: app?.digest ? shortDigest(app.digest).slice(0, 7) : app?.badge || "–", digest: app?.digest };
  }
  const jobs = step.members.map((m) => byId[m]).filter((n) => n && n.kind === "job" && n.meta?.in_latest);
  if (!jobs.length) return { state: "notrun", sub: "not in this run" };
  const st = jobs.map((j) => j.meta.status);
  const starts = jobs.map((j) => ts(j.meta.started_at)).filter(Boolean);
  const ends = jobs.map((j) => (j.meta.started_at && j.meta.duration != null ? ts(j.meta.started_at) + j.meta.duration * 1000 : null)).filter(Boolean);
  const elapsed = starts.length ? ((st.includes("running") ? now : Math.max(...ends, ...starts)) - Math.min(...starts)) / 1000 : null;
  if (jobs.some((j) => j.state === "failed")) {
    const sec = snap?.kpis?.security;
    const sub = step.id === "gate" && sec?.gate?.result === "FAIL" ? `${sec.gate.violations} critical issues` : "failed";
    return { state: "failed", sub };
  }
  if (st.includes("running")) return { state: "running", sub: fmtDuration(elapsed) };
  if (st.every((s) => s === "success")) return { state: "done", sub: fmtDuration(elapsed) };
  if (st.some((s) => s === "skipped" || s === "canceled")) return { state: "skipped", sub: "skipped" };
  return { state: "queued", sub: "waiting" };
}

const STEP_GLYPH = { done: Check, running: LoaderCircle, failed: X, queued: Clock, skipped: Minus, notrun: Minus, warn: TriangleAlert, unknown: Circle };

export function Hero({ snap, byId, now, onOpen }) {
  const p = snap?.pipeline;
  const ov = snap?.overall;
  let tone = "ok";
  let title = "Everything is working";
  let line = "";
  const down = (ov?.reasons || []).filter((r) => r.includes(": failed"));
  if (!snap) {
    tone = "wait"; title = "Connecting…"; line = "Waiting for the first data from the collector";
  } else if (down.length) {
    tone = "bad"; title = `${down[0].split(":")[0]} is down`; line = "Check it before running a pipeline";
  } else if (p && ["running", "pending", "created"].includes(p.status)) {
    const cur = STEPS.find((s) => stepInfo(s, byId, snap, now).state === "running");
    tone = "run"; title = `Pipeline #${p.id} is running`; line = `Now: ${cur ? cur.label : "starting"} · started ${fmtAgo(p.created_at, now)}`;
  } else if (p && p.status === "failed") {
    const at = STEPS.find((s) => stepInfo(s, byId, snap, now).state === "failed");
    const info = at ? stepInfo(at, byId, snap, now) : null;
    tone = "bad"; title = `Pipeline #${p.id} was blocked${at ? ` at ${at.label}` : ""}`;
    line = `${info && info.sub !== "failed" ? `${info.sub} · ` : ""}${p.merge_request ? `merge request !${p.merge_request.iid}` : p.ref} · ${fmtAgo(p.created_at, now)}`;
  } else if (p) {
    const live = byId.app;
    title = "Everything is working";
    line = p.ref === "main"
      ? `Release #${p.id} is live · ${fmtAgo(p.finished_at || p.created_at, now)}`
      : `Pipeline #${p.id} passed · ${fmtAgo(p.finished_at || p.created_at, now)}`;
    if (live?.state === "failed") { tone = "bad"; title = "The app is not running"; }
  }
  const Icon = { ok: Check, run: LoaderCircle, bad: X, wait: Clock }[tone];
  const attention = (ov?.reasons || []).filter((r) => !r.includes(": failed"));
  return (
    <section className={`hero tone-${tone}`} aria-live="polite">
      <div className="hero-icon"><Icon size={34} strokeWidth={2.6} className={tone === "run" ? "spin" : ""} /></div>
      <div className="hero-text">
        <h1 className="hero-title">{title}</h1>
        {line ? <p className="hero-line">{line}</p> : null}
      </div>
      <div className="hero-services">
        {SERVICES.map(([id, name]) => {
          const n = byId[id];
          const s = n?.state || "unknown";
          return (
            <button key={id} type="button" className={`svc st-${s}`} onClick={() => onOpen(id)} title={n?.summary}>
              <i />{name}
            </button>
          );
        })}
        {attention.length ? (
          <button type="button" className="hero-attn" onClick={() => {
            const svc = SERVICES.find(([sid]) => byId[sid] && !["healthy", "running"].includes(byId[sid].state));
            if (svc) onOpen(svc[0]);
          }}>{attention.length} needs attention</button>
        ) : null}
      </div>
    </section>
  );
}

export function Stepper({ snap, byId, now, open, onToggle, onOpen }) {
  const p = snap?.pipeline;
  const infos = STEPS.map((s) => stepInfo(s, byId, snap, now));
  return (
    <section className="block">
      <header className="block-head">
        <h2>Latest pipeline {p ? <a href={p.web_url} target="_blank" rel="noreferrer">#{p.id}</a> : null}</h2>
        {p ? <span className="block-meta">{p.merge_request ? `MR !${p.merge_request.iid}` : p.ref} · {p.duration ? fmtDuration(p.duration) : fmtAgo(p.created_at, now)}</span> : null}
      </header>
      <ol className="steps">
        {STEPS.map((s, i) => {
          const inf = infos[i];
          const G = STEP_GLYPH[inf.state] || Circle;
          const nextDone = i < STEPS.length - 1 && ["done", "running", "failed"].includes(infos[i + 1].state);
          return (
            <li key={s.id} className={`step s-${inf.state} ${open === s.id ? "is-open" : ""}`}>
              {i < STEPS.length - 1 ? <span className={`step-line ${nextDone ? "on" : ""}`} aria-hidden="true" /> : null}
              <button type="button" className="step-btn" onClick={() => onToggle(s.id)} aria-expanded={open === s.id}>
                <span className="step-dot"><G size={22} strokeWidth={2.6} className={inf.state === "running" ? "spin" : ""} /></span>
                <span className="step-label">{s.label}</span>
                {inf.digest ? <span className="digest-chip" style={digestStyle(inf.digest)}>{inf.sub}</span> : <span className="step-sub">{inf.sub}</span>}
              </button>
            </li>
          );
        })}
      </ol>
      {open ? <StepDetail step={STEPS.find((s) => s.id === open)} byId={byId} now={now} onOpen={onOpen} /> : null}
    </section>
  );
}

function StepDetail({ step, byId, now, onOpen }) {
  return (
    <div className="step-detail">
      {step.members.map((m) => {
        const n = byId[m];
        if (!n) return null;
        const meta = n.meta || {};
        const st = n.kind === "job" ? jobState(meta.status) : n.state;
        const time = meta.status === "running" && meta.started_at ? fmtDuration((now - ts(meta.started_at)) / 1000)
          : meta.duration != null ? fmtDuration(meta.duration) : "";
        return (
          <button key={m} type="button" className={`row st-${st}`} onClick={() => onOpen(m)}>
            <i className="row-dot" />
            <span className="row-name">{n.label}</span>
            <span className="row-fact">{n.kind === "job" && meta.in_latest === false ? "not in this run" : n.badge}</span>
            <span className="row-time">{time}</span>
            <span className="row-more">Details</span>
          </button>
        );
      })}
    </div>
  );
}

export function SecurityCard({ kpis }) {
  const s = kpis?.security;
  const tv = s?.trivy?.by_severity || {};
  const items = [["Critical", tv.CRITICAL || 0, "bad"], ["High", tv.HIGH || 0, "warn"], ["Secrets", s?.trivy?.secrets || 0, "bad"]];
  return (
    <section className="block card-block">
      <header className="block-head"><h2>Security</h2><span className="block-meta">latest scan</span></header>
      <div className="bignums">
        {items.map(([k, v, t]) => (
          <div key={k} className={`bignum ${v ? `t-${t}` : "t-zero"}`}><b>{v}</b><span>{k}</span></div>
        ))}
      </div>
      <p className={`gate-pill ${s?.gate?.result === "FAIL" ? "t-bad" : s?.gate?.result === "PASS" ? "t-ok" : ""}`}>
        Quality gate {s?.gate?.result || "–"}
      </p>
    </section>
  );
}

export function SupplyCard({ kpis }) {
  const sc = kpis?.security?.supply_chain || {};
  const a = sc.attached || {};
  const checks = [
    ["Image signed", a.signature], ["SBOM attached", a.sbom], ["Provenance attached", a.provenance],
    ["Only signed images allowed", sc.policies ? sc.enforce === sc.policies : null],
    ["Running app = latest build", sc.running_matches_build],
  ];
  return (
    <section className="block card-block">
      <header className="block-head"><h2>Supply chain</h2><span className="block-meta">latest build</span></header>
      <ul className="checklist">
        {checks.map(([k, v]) => (
          <li key={k} className={v === true ? "c-ok" : v === false ? "c-bad" : "c-unk"}>
            {v === true ? <Check size={16} strokeWidth={3} /> : v === false ? <X size={16} strokeWidth={3} /> : <Minus size={16} />}{k}
          </li>
        ))}
      </ul>
    </section>
  );
}

export function DeliveryCard({ kpis }) {
  const d = kpis?.delivery;
  const loaded = d?.loaded;
  const cells = loaded ? [
    ["Deploys", d.deployment_frequency.d30, d.deployment_frequency.definition],
    ["Lead time", fmtDuration(d.lead_time.p50_s), `median, ${d.lead_time.definition}`],
    ["Fail rate", d.change_fail_rate.rate == null ? "–" : `${Math.round(d.change_fail_rate.rate * 100)}%`, d.change_fail_rate.definition],
    ["Recovery", d.recovery_time.p50_s == null ? "–" : fmtDuration(d.recovery_time.p50_s), `median, ${d.recovery_time.definition}`],
  ] : [["Deploys", "…"], ["Lead time", "…"], ["Fail rate", "…"], ["Recovery", "…"]];
  return (
    <section className="block card-block">
      <header className="block-head"><h2>Delivery</h2><span className="block-meta">last 30 days</span></header>
      <div className="grid4">
        {cells.map(([k, v, hint]) => <div key={k} className="cell" title={hint}><b>{v}</b><span>{k}</span></div>)}
      </div>
    </section>
  );
}

export function RecentRuns({ kpis, current }) {
  const runs = kpis?.pipelines?.runs || [];
  const max = Math.max(1, ...runs.map((r) => r.duration || 0));
  const rate = kpis?.pipelines?.success_rate;
  return (
    <section className="block">
      <header className="block-head"><h2>Recent pipelines</h2>
        <span className="block-meta">{rate == null ? "" : `${Math.round(rate * 100)}% passed · green ok, red failed · taller = slower`}</span></header>
      <div className="runs-bars">
        {runs.map((r) => (
          <a key={r.id} href={r.web_url} target="_blank" rel="noreferrer" className={`rbar st-${jobState(r.status)} ${r.id === current ? "is-current" : ""}`}
            title={`#${r.id} · ${r.status} · ${r.ref}${r.duration ? ` · ${fmtDuration(r.duration)}` : ""}`}>
            <span style={{ height: `${Math.max(8, ((r.duration || 0) / max) * 100)}%` }} />
          </a>
        ))}
      </div>
    </section>
  );
}
