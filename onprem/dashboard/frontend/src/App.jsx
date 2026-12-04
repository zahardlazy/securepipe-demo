import { Component, useEffect, useMemo, useState } from "react";
import SidePanel, { ActivityPanel } from "./SidePanel.jsx";
import SystemMap from "./SystemMap.jsx";
import { History, RunTimeline } from "./Timeline.jsx";
import { DeliveryCard, Hero, RecentRuns, SecurityCard, Stepper, SupplyCard } from "./Overview.jsx";
import { useLiveState, useNow } from "./live.js";
import { fmtAgo } from "./format.js";

const TABS = [["overview", "Overview"], ["timeline", "Timeline"], ["map", "System map"]];

class Guard extends Component {
  constructor(props) {
    super(props);
    this.state = { error: null };
  }

  static getDerivedStateFromError(error) {
    return { error };
  }

  componentDidCatch(error, info) {
    console.error("view crashed", error, info?.componentStack);
  }

  render() {
    if (!this.state.error) return this.props.children;
    return (
      <div className="crash" role="alert">
        <h2>This view stopped working</h2>
        <pre>{String(this.state.error?.message || this.state.error)}</pre>
        <button type="button" onClick={() => this.setState({ error: null })}>Try again</button>
      </div>
    );
  }
}

function LiveBadge({ snap, conn, skew, now }) {
  const sources = snap ? Object.entries(snap.sources) : [];
  const down = sources.filter(([, s]) => s.ok === false);
  const tone = conn !== "live" || down.length ? "warn" : "ok";
  const text = conn !== "live" ? conn : down.length ? `${down.length} source down` : "Live";
  const tip = [
    ...sources.map(([n, s]) => `${n}: ${s.ok ? "ok" : s.error || "waiting"}`),
    snap ? `updated ${fmtAgo(snap.generated_at, now)}` : "",
    Math.abs(skew) > 10000 ? `WSL clock ${Math.round(skew / 1000)}s off this PC (corrected)` : "",
  ].filter(Boolean).join("\n");
  return <span className={`live t-${tone}`} title={tip}><i />{text}</span>;
}

export default function App() {
  const { snap, conn, skew } = useLiveState();
  const now = useNow(1000) + skew;
  const [tab, setTab] = useState("overview");
  const [selected, setSelected] = useState(null);
  const [openStep, setOpenStep] = useState(null);
  const byId = useMemo(() => Object.fromEntries((snap?.nodes || []).map((n) => [n.id, n])), [snap]);

  useEffect(() => {
    const onKey = (ev) => { if (ev.key === "Escape") setSelected(null); };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  return (
    <div className="shell">
      <header className="nav">
        <span className="nav-brand">SecurePipe</span>
        <nav className="tabs" role="tablist">
          {TABS.map(([id, label]) => (
            <button key={id} type="button" role="tab" aria-selected={tab === id} className={`tab ${tab === id ? "on" : ""}`}
              onClick={() => setTab(id)}>{label}</button>
          ))}
        </nav>
        <button type="button" className="nav-link" onClick={() => setSelected("__activity")}>Activity</button>
        <LiveBadge snap={snap} conn={conn} skew={skew} now={now} />
      </header>

      {tab === "overview" ? (
        <main className="page">
          <Hero snap={snap} byId={byId} now={now} onOpen={setSelected} />
          <Stepper snap={snap} byId={byId} now={now} open={openStep}
            onToggle={(id) => setOpenStep(openStep === id ? null : id)} onOpen={setSelected} />
          <div className="cards3">
            <SecurityCard kpis={snap?.kpis} />
            <SupplyCard kpis={snap?.kpis} />
            <DeliveryCard kpis={snap?.kpis} />
          </div>
          <RecentRuns kpis={snap?.kpis} current={snap?.pipeline?.id} />
        </main>
      ) : null}

      {tab === "timeline" ? (
        <main className="page page-wide">
          <section className="block tl-block">
            <RunTimeline snap={snap} now={now} selected={selected} onPick={setSelected} />
          </section>
          <section className="block hist-block">
            <History runs={snap?.kpis?.pipelines?.runs || []} current={snap?.pipeline?.id} />
          </section>
        </main>
      ) : null}

      {tab === "map" ? (
        <main className="page-map">
          <Guard key="map"><SystemMap snap={snap} byId={byId} now={now} selected={selected} onSelect={setSelected} /></Guard>
        </main>
      ) : null}

      {selected === "__activity" ? (
        <ActivityPanel changes={snap?.changes || []} now={now} onClose={() => setSelected(null)} onPick={setSelected} />
      ) : selected ? (
        <SidePanel id={selected} light={byId[selected]} version={snap?.version} now={now} onClose={() => setSelected(null)} />
      ) : null}
    </div>
  );
}
