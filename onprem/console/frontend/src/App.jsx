import { Component, useMemo, useState } from "react";
import { ActionList, ActionMenu, BaseStyles, IconButton, ThemeProvider } from "@primer/react";
import { AlertIcon, BellIcon, CloudIcon, ContainerIcon, HistoryIcon, HomeIcon, LogIcon, MoonIcon, PlayIcon, RocketIcon, ServerIcon, ShieldCheckIcon, SunIcon, WorkflowIcon }
  from "@primer/octicons-react";
import SystemMap from "./SystemMap.jsx";
import { useLiveState, useNow } from "./live.js";
import { fmtAgo } from "./format.js";
import { useRoute } from "./ui.jsx";
import Search from "./Search.jsx";
import Overview, { SERVICES } from "./pages/Overview.jsx";
import { JobPage, PipelinePage, PipelinesPage } from "./pages/Pipelines.jsx";
import { ServicePage, ServicesPage } from "./pages/Services.jsx";
import { ActivityPage, ImagesPage, IncidentsPage } from "./pages/Records.jsx";
import IncidentPage from "./pages/Incident.jsx";
import AwsPage from "./pages/Aws.jsx";
import AuditPage from "./pages/Audit.jsx";
import AlertsPage from "./pages/Alerts.jsx";

const PORTAL = "http://localhost:7007/create/templates/default";
const NAV = [["", [["", "Overview", HomeIcon]]], ["Build", [["pipelines", "Pipelines", PlayIcon], ["images", "Images", ContainerIcon]]],
  ["Secure", [["incidents", "Incidents", AlertIcon], ["audit", "Audit", LogIcon]]],
  ["Operate", [["services", "Services", ServerIcon], ["map", "System map", WorkflowIcon], ["activity", "Activity", HistoryIcon], ["alerts", "Alerts", BellIcon], ["aws", "AWS", CloudIcon]]]];
const PAGES = NAV.flatMap(([, items]) => items);
const OPERATIONS = [["verify-image", "Verify an image"], ["deploy-image", "Deploy an image"], ["incident-respond", "Quarantine an image"]];

class Guard extends Component {
  constructor(props) { super(props); this.state = { error: null }; }
  static getDerivedStateFromError(error) { return { error }; }
  render() {
    return this.state.error ? (
      <div className="page"><h1 className="title">This page stopped working</h1>
        <pre className="pre">{String(this.state.error.message || this.state.error)}</pre><a href="#/">Back to overview</a></div>
    ) : this.props.children;
  }
}

export default function App() {
  const [mode, setMode] = useState(() => localStorage.getItem("mode") || "night");
  const dark = mode !== "day";
  const { snap, conn, skew } = useLiveState();
  const now = useNow() + skew;
  const { parts, query } = useRoute();
  const byId = useMemo(() => Object.fromEntries((snap?.nodes || []).map((n) => [n.id, n])), [snap]);
  const section = { jobs: "pipelines" }[parts[0]] || parts[0] || "";
  const open = (snap?.incidents || []).filter((i) => i.state === "opened").length;
  const down = Object.entries(snap?.sources || {}).filter(([, s]) => s.ok === false).map(([n]) => n);
  const live = conn === "live" && !down.length;
  const p = { snap, byId, now, query };

  // the map draws jobs and services; each opens its own page
  const openNode = (id) => {
    if (!id) return;
    const job = snap.swimlane.flatMap((l) => l.jobs).find((j) => j.name === id);
    window.location.hash = byId[id]?.kind === "job" ? (job ? `#/jobs/${job.id}` : "#/pipelines")
      : id === "developer" ? `#/pipelines/${snap.pipeline?.id}` : `#/services/${id}`;
  };

  const page = {
    "": <Overview {...p} />,
    pipelines: parts[1] ? <PipelinePage key={parts[1]} id={parts[1]} tab={parts[2]} {...p} /> : <PipelinesPage {...p} />,
    jobs: <JobPage key={parts[1]} id={parts[1]} {...p} />,
    incidents: parts[1] ? <IncidentPage iid={Number(parts[1])} {...p} /> : <IncidentsPage {...p} />,
    images: <ImagesPage {...p} />,
    services: parts[1] ? <ServicePage key={parts[1]} id={parts[1]} tab={parts[2]} {...p} /> : <ServicesPage {...p} />,
    map: <div className="page-map">{snap ? <SystemMap snap={snap} byId={byId} now={now} selected={null} onSelect={openNode} /> : null}</div>,
    activity: <ActivityPage {...p} />,
    aws: <AwsPage {...p} />,
    audit: <AuditPage {...p} />,
    alerts: <AlertsPage {...p} />,
  }[parts[0] || ""] || <div className="page"><h1 className="title">Page not found</h1><a href="#/">Back to overview</a></div>;

  return (
    <ThemeProvider colorMode={dark ? "night" : "day"} dayScheme="light" nightScheme="dark">
      <BaseStyles>
        <div className="shell">
          <header className="topbar">
            <a className="brand" href="#/"><ShieldCheckIcon size={24} />SecurePipe</a>
            <Search pages={PAGES} services={SERVICES.map((id) => byId[id]).filter(Boolean)} snap={snap} />
            <div className="end"><span className="row small muted" title={snap ? `Updated ${fmtAgo(snap.generated_at, now)}` : ""}>
              <span className={`dot st-${live ? "healthy" : "warning"}`} />
              {live ? "Live" : down.length ? `No data from ${down.join(", ")}` : conn}
            </span>
            <ActionMenu>
              <ActionMenu.Button leadingVisual={RocketIcon}>Operations</ActionMenu.Button>
              <ActionMenu.Overlay width="medium"><ActionList>
                {OPERATIONS.map(([id, t]) => (
                  <ActionList.LinkItem key={id} href={`${PORTAL}/${id}`} target="_blank" rel="noreferrer">{t}
                    <ActionList.Description variant="block">Opens in the portal</ActionList.Description></ActionList.LinkItem>))}
              </ActionList></ActionMenu.Overlay>
            </ActionMenu>
            <IconButton icon={dark ? SunIcon : MoonIcon} variant="invisible" aria-label={dark ? "Use light theme" : "Use dark theme"}
              onClick={() => { const m = dark ? "day" : "night"; localStorage.setItem("mode", m); setMode(m); }} /></div>
          </header>
          <nav className="sidebar" aria-label="Main">
            {NAV.map(([group, items]) => <div key={group}>{group ? <h2 className="nav-h">{group}</h2> : null}
              {items.map(([id, label, Icon]) => (
                <a key={id} className="nav" href={`#/${id}`} title={label} aria-current={section === id ? "page" : undefined}><Icon /><span className="lbl grow">{label}</span>
                  {id === "incidents" && open ? <span className="count hot">{open}</span> : null}</a>))}</div>)}
          </nav>
          <main className="main"><Guard key={parts.join("/")}>{page}</Guard></main>
        </div>
      </BaseStyles>
    </ThemeProvider>
  );
}
