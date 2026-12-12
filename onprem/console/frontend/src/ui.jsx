import { useCallback, useEffect, useState } from "react";
import { Spinner } from "@primer/react";
import { AlertIcon, CheckIcon, ClockIcon, DashIcon, QuestionIcon, SkipIcon, XCircleFillIcon, XIcon } from "@primer/octicons-react";
import { STATE_LABEL, jobState } from "./format.js";

const ICON = { healthy: CheckIcon, failed: XIcon, warning: AlertIcon, queued: ClockIcon, skipped: SkipIcon, unknown: QuestionIcon, not_deployed: DashIcon };
const PIPE_LABEL = { success: "Passed", failed: "Failed", running: "Running", canceled: "Canceled", skipped: "Skipped", pending: "Pending", created: "Created", manual: "Manual" };

// GitLab reports skipped and canceled jobs; they are neither good nor bad, so they stay grey
export const stateOf = (status, allow) => (["skipped", "canceled", "manual"].includes(status) ? "skipped" : jobState(status, allow));
export const statusText = (s) => PIPE_LABEL[s] || s;

const cls = (state) => `st-${state === "skipped" ? "queued" : state || "unknown"}`;

// GitLab's status mark: a ring in the colour of the state with one sign in it
export function StateIcon({ state, size = 16, label }) {
  const I = ICON[state] || QuestionIcon;
  return <span className={`ci ${cls(state)}`} style={{ width: size + 4, height: size + 4 }} role="img" aria-label={label || STATE_LABEL[state] || state || "Unknown"}>
    {state === "running" ? <i /> : state === "warning" ? <b style={{ fontSize: size * 0.8, lineHeight: 1 }}>!</b> : <I size={Math.round(size * 0.7)} />}</span>;
}

export function StatePill({ state, children }) {
  return <span className={`ci-pill ${cls(state)}`}><StateIcon state={state} />{children || STATE_LABEL[state] || state}</span>;
}

export const Who = ({ name }) => (name ? <span className="who"><i>{name[0]}</i>{name}</span> : null);

export function useRoute() {
  const read = () => {
    const [path, query] = window.location.hash.replace(/^#\/?/, "").split("?");
    return { parts: path.split("/").filter(Boolean).map(decodeURIComponent), query: new URLSearchParams(query || "") };
  };
  const [route, setRoute] = useState(read);
  useEffect(() => {
    const on = () => { setRoute(read()); document.querySelector(".main")?.scrollTo(0, 0); };
    window.addEventListener("hashchange", on);
    return () => window.removeEventListener("hashchange", on);
  }, []);
  return route;
}

// GET + refresh; keeps the last good data on screen and reports the error next to it
export function useApi(url, everyMs) {
  const [st, setSt] = useState({ url: null, data: null, error: null });
  const load = useCallback((signal) => fetch(url, { signal })
    .then(async (r) => (r.ok ? r.json() : Promise.reject(new Error((await r.json().catch(() => ({}))).detail || `HTTP ${r.status}`))))
    .then((data) => setSt({ url, data, error: null }))
    .catch((e) => e.name !== "AbortError" && setSt((s) => ({ url, data: s.url === url ? s.data : null, error: e.message }))), [url]);
  useEffect(() => {
    if (!url) return undefined;
    const ctl = new AbortController();
    load(ctl.signal);
    const t = everyMs ? setInterval(() => !document.hidden && load(ctl.signal), everyMs) : null;
    return () => { ctl.abort(); clearInterval(t); };
  }, [url, everyMs, load]);
  return st.url === url ? { data: st.data, error: st.error } : { data: null, error: null };
}

export function Box({ title, aside, children, pad = true }) {
  return <section className="box">{title ? <header className="box-head"><h2 className="grow">{title}</h2>{aside}</header> : null}{pad ? <div className="box-body">{children}</div> : children}</section>;
}

export function Crumbs({ items }) {
  return <nav className="crumbs" aria-label="Breadcrumb">{items.map(([t, h], i) => <span key={t}>{i ? "/ " : ""}{h ? <a href={h}>{t}</a> : t}</span>)}</nav>;
}

export function Meta({ rows }) {
  return <dl className="meta">{rows.filter(([, v]) => v !== null && v !== undefined && v !== "").map(([k, v]) => <div key={k}><dt>{k}</dt><dd>{v}</dd></div>)}</dl>;
}

export function Loading({ error, what }) {
  return error ? <div className="banner bad"><XCircleFillIcon /><span>Could not load {what}: {error}</span></div>
    : <div className="row muted"><Spinner size="small" /> Loading {what}…</div>;
}

export const refName = (ref) => { const m = /merge-requests\/(\d+)/.exec(ref || ""); return m ? `!${m[1]}` : ref; };
