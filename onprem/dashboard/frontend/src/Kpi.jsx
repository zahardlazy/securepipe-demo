import { fmtAgo, fmtDuration, jobState } from "./format.js";

function Card({ title, value, unit, sub, tone, children, hint }) {
  return (
    <div className={`kpi ${tone ? `tone-${tone}` : ""}`} title={hint}>
      <p className="kpi-title">{title}</p>
      <p className="kpi-value">{value ?? "–"}{unit ? <span className="kpi-unit">{unit}</span> : null}</p>
      {children}
      {sub ? <p className="kpi-sub">{sub}</p> : null}
    </div>
  );
}

function Sparkbars({ runs }) {
  const max = Math.max(1, ...runs.map((r) => r.duration || 0));
  return (
    <svg className="spark" viewBox={`0 0 ${runs.length * 7} 26`} preserveAspectRatio="none" aria-hidden="true">
      {runs.map((r, i) => {
        const h = Math.max(2, ((r.duration || 0) / max) * 24);
        return <rect key={r.id} x={i * 7} y={26 - h} width={5} height={h} rx={1} className={`sb st-${jobState(r.status)}`} />;
      })}
    </svg>
  );
}

const pct = (x) => (x == null ? "–" : `${(x * 100).toFixed(x >= 0.1 || x === 0 ? 0 : 1)}`);

export default function KpiStrip({ kpis, now }) {
  if (!kpis) return <section className="kpis" />;
  const d = kpis.delivery;
  const p = kpis.pipelines;
  if (!d.loaded) {
    return (
      <section className="kpis" aria-label="Key indicators">
        <div className="kpi-group">
          <p className="kpi-group-title">Delivery <span>{d.error ? `history unavailable: ${d.error}` : "loading pipeline history…"}</span></p>
          <div className="kpi-row">
            {["Deployments", "Change lead time", "Change fail rate", "Recovery time"].map((t) => (
              <Card key={t} title={t} value="…" sub={d.error ? "unknown" : "loading"} />
            ))}
          </div>
        </div>
      </section>
    );
  }
  const s = kpis.security;
  const sc = s.supply_chain;
  const tv = s.trivy.by_severity || {};
  const basis = `last ${d.basis.main_pipelines} main pipelines since ${d.basis.oldest ? new Date(d.basis.oldest).toLocaleDateString(undefined, { month: "short", day: "numeric" }) : "–"}`;
  const att = sc.attached;
  return (
    <section className="kpis" aria-label="Key indicators">
      <div className="kpi-group">
        <p className="kpi-group-title">Delivery <span>DORA keys · {basis}</span></p>
        <div className="kpi-row">
          <Card title="Deployments" value={d.deployment_frequency.d30} unit="/30d"
            sub={`${d.deployment_frequency.d7} in 7d · last ${fmtAgo(d.deployment_frequency.last, now)}`}
            hint={d.deployment_frequency.definition} />
          <Card title="Change lead time" value={d.lead_time.p50_s != null ? fmtDuration(d.lead_time.p50_s) : null} unit="p50"
            sub={`p90 ${fmtDuration(d.lead_time.p90_s)} · n=${d.lead_time.n}`} hint={d.lead_time.definition} />
          <Card title="Change fail rate" value={pct(d.change_fail_rate.rate)} unit="%"
            tone={d.change_fail_rate.rate > 0.3 ? "bad" : d.change_fail_rate.rate > 0.15 ? "warn" : null}
            sub={`${d.change_fail_rate.failed}/${d.change_fail_rate.total} main pipelines · proxy`}
            hint={d.change_fail_rate.definition} />
          <Card title="Recovery time" value={d.recovery_time.p50_s != null ? fmtDuration(d.recovery_time.p50_s) : "none"}
            unit={d.recovery_time.p50_s != null ? "p50" : null}
            tone={d.recovery_time.open_failure ? "bad" : null}
            sub={d.recovery_time.open_failure ? "main is failing now" : `n=${d.recovery_time.n} recoveries`}
            hint={d.recovery_time.definition} />
        </div>
      </div>
      <div className="kpi-group">
        <p className="kpi-group-title">Pipelines <span>last {p.n} finished</span></p>
        <div className="kpi-row">
          <Card title="Success rate" value={pct(p.success_rate)} unit="%"
            tone={p.success_rate != null && p.success_rate < 0.6 ? "warn" : null}
            sub={`p50 ${fmtDuration(p.p50_s)} · p90 ${fmtDuration(p.p90_s)}`}>
            <Sparkbars runs={p.runs} />
          </Card>
        </div>
      </div>
      <div className="kpi-group">
        <p className="kpi-group-title">Security <span>latest scan · #{s.trivy.pipeline ?? "–"}</span></p>
        <div className="kpi-row">
          <Card title="Open findings" value={(tv.CRITICAL || 0) + (s.trivy.secrets || 0)} unit="critical"
            tone={(tv.CRITICAL || 0) + (s.trivy.secrets || 0) ? "bad" : "ok"}
            sub={`SCA C${tv.CRITICAL || 0} H${tv.HIGH || 0} · secrets ${s.trivy.secrets} · SAST err ${(s.semgrep.by_severity || {}).ERROR || 0}`} />
          <Card title="Quality gate" value={s.gate.result || "–"}
            tone={s.gate.result === "FAIL" ? "bad" : s.gate.result === "PASS" ? "ok" : null}
            sub={s.gate.result === "FAIL" ? `${s.gate.violations} violations · #${s.gate.pipeline}` : `#${s.gate.pipeline ?? "–"}`} />
        </div>
      </div>
      <div className="kpi-group">
        <p className="kpi-group-title">Supply chain <span>latest build in Harbor</span></p>
        <div className="kpi-row">
          <Card title="Provenance" value={att ? `${Object.values(att).filter(Boolean).length}/3` : "–"} unit="attached"
            tone={att ? (Object.values(att).every(Boolean) ? "ok" : "bad") : null}
            sub={att ? Object.entries(att).map(([k, v]) => `${k} ${v ? "✓" : "✗"}`).join(" · ") : "no build data"} />
          <Card title="Admission" value={`${sc.enforce}/${sc.policies}`} unit="enforce"
            tone={sc.running_matches_build === false || sc.report_fail ? "warn" : "ok"}
            sub={`running = latest build ${sc.running_matches_build === true ? "✓" : sc.running_matches_build === false ? "✗" : "?"} · report fail ${sc.report_fail ?? "?"}`} />
        </div>
      </div>
    </section>
  );
}
