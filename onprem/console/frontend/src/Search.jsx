import { useEffect, useRef, useState } from "react";
import { SearchIcon } from "@primer/octicons-react";

/* Go to anything by name or number. "/" puts the cursor here, as in GitLab and GitHub. */
export default function Search({ pages, services, snap }) {
  const [q, setQ] = useState("");
  const [open, setOpen] = useState(false);
  const [at, setAt] = useState(0);
  const input = useRef(null);
  useEffect(() => {
    const on = (e) => { if (e.key === "/" && !/INPUT|TEXTAREA|SELECT/.test(document.activeElement?.tagName)) { e.preventDefault(); input.current?.focus(); } };
    window.addEventListener("keydown", on);
    return () => window.removeEventListener("keydown", on);
  }, []);

  const n = q.trim().toLowerCase().replace(/^#/, "");
  const all = [
    ...pages.map(([id, t]) => ["Page", t, `#/${id}`]),
    ...services.map((s) => ["Service", s.label, `#/services/${s.id}`]),
    ...(snap?.incidents || []).map((i) => ["Incident", `#${i.iid} ${i.what}`, `#/incidents/${i.iid}`]),
    ...(snap?.swimlane || []).flatMap((l) => l.jobs).map((j) => ["Job", `${j.name} in #${snap.pipeline?.id}`, `#/jobs/${j.id}`]),
  ];
  const hits = (n ? all.filter(([, t]) => t.toLowerCase().includes(n)) : all.slice(0, pages.length)).slice(0, 8);
  if (/^\d+$/.test(n)) hits.unshift(["Pipeline", `#${n}`, `#/pipelines/${n}`]);
  if (n) hits.push(["Search", `Pipelines matching "${q.trim()}"`, `#/pipelines?q=${encodeURIComponent(q.trim())}`]);
  const go = (href) => { window.location.hash = href; setOpen(false); setQ(""); input.current?.blur(); };
  const key = (e) => {
    if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); setAt((at + (e.key === "ArrowDown" ? 1 : hits.length - 1)) % hits.length); }
    if (e.key === "Enter" && hits[at]) go(hits[at][2]);
    if (e.key === "Escape") input.current?.blur();
  };
  return (
    <div className="find-box"><SearchIcon />
      <input ref={input} value={q} placeholder="Search or go to…" aria-label="Search or go to" onFocus={() => setOpen(true)} onBlur={() => setOpen(false)}
        onChange={(e) => { setQ(e.target.value); setAt(0); setOpen(true); }} onKeyDown={key} />
      {open ? null : <kbd>/</kbd>}
      {open && hits.length ? <div className="find-list" role="listbox">{hits.map(([kind, t, href], i) => (
        <a key={href} role="option" aria-selected={i === at} href={href} onMouseEnter={() => setAt(i)} onMouseDown={(e) => { e.preventDefault(); go(href); }}>
          <span className="kind small">{kind}</span><span className="ellipsis">{t}</span></a>))}</div> : null}
    </div>
  );
}
