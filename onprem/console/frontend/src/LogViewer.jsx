import { useEffect, useMemo, useRef, useState } from "react";
import { Button, IconButton, Select, TextInput } from "@primer/react";
import { ChevronDownIcon, ChevronUpIcon, CopyIcon, DownloadIcon, SearchIcon } from "@primer/octicons-react";
import { Loading, useApi } from "./ui.jsx";

const ERR = /\b(error|fatal|failed|failure|denied|panic|traceback|leaks found: [1-9]\d*|refused|forbidden|level=error)\b/i;
const NOT_ERR = /\b(0 (errors?|failed|failures?)|no errors?|(errors?|failed)[=:] ?0)\b/i;
const WRN = /\bwarn(ing)?\b/i;
// logs carry UTC times; show them in the reader's time zone, like every other time on the page
const local = (t) => { const [h, m, s] = t.split(":").map(Number); const x = (h * 60 + m - new Date().getTimezoneOffset() + 2880) % 1440; return [Math.floor(x / 60), x % 60, s].map((v) => String(v).padStart(2, "0")).join(":"); };
const parse = (raw, n) => {
  const m = /^(\d\d:\d\d:\d\d) (.*)$/s.exec(raw);
  const text = m ? m[2] : raw;
  return { n, time: m ? local(m[1]) : "", text, kind: /^\$ /.test(text) ? "cmd" : ERR.test(text) && !NOT_ERR.test(text) ? "err" : WRN.test(text) ? "wrn" : "" };
};

function Marked({ text, q }) {
  if (!q) return text || " ";
  const out = []; const low = text.toLowerCase(); let i = 0;
  for (let at = low.indexOf(q); at >= 0; at = low.indexOf(q, i)) { out.push(text.slice(i, at), <mark key={at}>{text.slice(at, at + q.length)}</mark>); i = at + q.length; }
  return <>{out}{text.slice(i)}</>;
}

/* One log, whatever it comes from: CI job, container or pod. */
export default function LogViewer({ url, live, toError, name, source, sources, onSource }) {
  const [follow, setFollow] = useState(live);
  const { data, error } = useApi(url, follow ? 3000 : 0);
  const [q, setQ] = useState("");
  const [only, setOnly] = useState(false);
  const [cur, setCur] = useState(-1);
  const [copied, setCopied] = useState(false);
  const box = useRef(null);
  const lines = useMemo(() => (data?.lines || []).map((l, i) => parse(l, (data.first || 1) + i)), [data]);
  const needle = q.trim().toLowerCase();
  const errors = useMemo(() => lines.filter((l) => l.kind === "err"), [lines]);
  const hits = useMemo(() => (needle ? lines.filter((l) => l.text.toLowerCase().includes(needle)) : only ? errors : []), [lines, needle, only, errors]);
  const shown = only ? errors.filter((l) => !needle || l.text.toLowerCase().includes(needle)) : lines;

  useEffect(() => setCur(-1), [needle, only, url]);
  useEffect(() => { if (follow && box.current) box.current.scrollTop = box.current.scrollHeight; }, [lines, follow]);
  // a failed job opens on the first error, not on line 1
  const jumped = useRef(false);
  useEffect(() => {
    if (!toError || jumped.current || !errors.length || !box.current) return;
    jumped.current = true;
    const jump = () => {
      const el = box.current?.querySelector(`[data-n="${errors[0].n}"]`);
      if (el) box.current.scrollTop = el.offsetTop - box.current.offsetTop - 60;
    };
    // the box and the lines keep changing size while the rest of the page loads: hold the place until the reader takes over
    const el = box.current, watch = new ResizeObserver(jump);
    watch.observe(el); el.querySelectorAll(".ln").forEach((x) => watch.observe(x));
    const stop = () => watch.disconnect();
    ["wheel", "pointerdown", "keydown", "touchstart"].forEach((t) => el.addEventListener(t, stop, { once: true, passive: true }));
    setTimeout(stop, 5000);
  }, [errors, toError]);
  const go = (d) => {
    if (!hits.length) return;
    const i = (cur + d + hits.length) % hits.length;
    setCur(i); setFollow(false);
    box.current?.querySelector(`[data-n="${hits[i].n}"]`)?.scrollIntoView({ block: "center" });
  };
  const text = () => lines.map((l) => `${l.time} ${l.text}`.trim()).join("\n");
  const save = () => { const a = document.createElement("a"); a.href = URL.createObjectURL(new Blob([text()], { type: "text/plain" })); a.download = `${name}.log`; a.click(); URL.revokeObjectURL(a.href); };

  return (
    <section className="log" aria-label={`Log of ${name}`}>
      <div className="log-bar">
        {sources?.length > 1 ? <Select aria-label="Log source" value={source || data?.source || ""} onChange={(e) => onSource(e.target.value)}>
          {sources.map((s) => <Select.Option key={s.id} value={s.id}>{s.label}</Select.Option>)}</Select> : null}
        <TextInput className="grow" leadingVisual={SearchIcon} placeholder="Search log" aria-label="Search log" value={q} onChange={(e) => setQ(e.target.value)}
          onKeyDown={(e) => e.key === "Enter" && go(e.shiftKey ? -1 : 1)} />
        {needle ? <span className="small muted">{hits.length ? `${cur + 1 || "–"} of ${hits.length}` : "No matches"}</span> : null}
        <IconButton icon={ChevronUpIcon} aria-label="Previous match" onClick={() => go(-1)} disabled={!hits.length} />
        <IconButton icon={ChevronDownIcon} aria-label="Next match" onClick={() => go(1)} disabled={!hits.length} />
        <Button onClick={() => setOnly(!only)} aria-pressed={only} variant={only ? "primary" : "default"} count={errors.length} disabled={!errors.length && !only}>Errors</Button>
        <Button onClick={() => setFollow(!follow)} aria-pressed={follow} variant={follow ? "primary" : "default"}>Follow</Button>
        <IconButton icon={CopyIcon} aria-label={copied ? "Copied" : "Copy log"} onClick={() => navigator.clipboard.writeText(text()).then(() => { setCopied(true); setTimeout(() => setCopied(false), 1500); })} />
        <IconButton icon={DownloadIcon} aria-label="Download log" onClick={save} />
      </div>
      {!data || error ? <div className="box-body"><Loading error={error} what="the log" /></div> : null}
      <div className="log-lines" ref={box} tabIndex={0}>
        {data?.first > 1 ? <div className="ln"><i /><time /><span className="muted">Showing the last {data.lines.length} of {data.total} lines</span></div> : null}
        {data && !shown.length ? <div className="ln"><i /><time /><span className="muted">{only ? "No errors in this log." : "This log is empty."}</span></div> : null}
        {shown.map((l) => <div key={l.n} data-n={l.n} className={`ln ${l.kind} ${cur >= 0 && hits[cur]?.n === l.n ? "cur" : ""}`}><i>{l.n}</i><time>{l.time}</time><span><Marked text={l.text} q={needle} /></span></div>)}
      </div>
    </section>
  );
}
