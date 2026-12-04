import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Controls, MarkerType, ReactFlow, ReactFlowProvider, useReactFlow } from "@xyflow/react";
import { JobCard, RailCard, StageGroup } from "./FlowNode.jsx";
import LabeledEdge from "./LabeledEdge.jsx";
import {
  CANVAS_H, CANVAS_W, CARD_GAP, CARD_H, CARD_W, GROUP_H, GROUP_HEAD, GROUP_W, GROUPS, RAIL, RAIL_H, RAIL_W, absolutePositions,
  groupX,
} from "./layout.js";
import { STATE_LABEL, fmtAgo, fmtTime } from "./format.js";

const nodeTypes = { job: JobCard, rail: RailCard, stage: StageGroup };
const edgeTypes = { labeled: LabeledEdge };
// fixed sizes: React Flow keeps a node at visibility:hidden until it has dimensions; with explicit sizes it never
// depends on ResizeObserver (paused in hidden/background webviews such as the Qoder in-app browser)
const dims = (w, h) => ({ width: w, height: h, measured: { width: w, height: h } });
const ABS = absolutePositions();

function groupState(members) {
  const s = members.map((m) => m.state);
  if (s.includes("failed")) return "failed";
  if (s.includes("running")) return "running";
  if (s.includes("queued")) return "queued";
  if (s.includes("warning")) return "warning";
  if (s.length && s.every((x) => x === "healthy")) return "healthy";
  return "unknown";
}

function handlesFor(src, dst) {
  const a = ABS[src];
  const b = ABS[dst];
  if (!a || !b) return {};
  // between two stage columns always run left -> right; go vertical only within a column or to/from the rail
  const inColumns = !(src in RAIL) && !(dst in RAIL);
  if (inColumns && Math.abs(a.x - b.x) > 20) return a.x < b.x ? { sourceHandle: "r", targetHandle: "l" } : { sourceHandle: "b", targetHandle: "t" };
  if (b.y >= a.y + a.h - 4) return { sourceHandle: "b", targetHandle: "t" };
  if (b.y + b.h <= a.y + 4) return { sourceHandle: "ts", targetHandle: "bt" };
  return { sourceHandle: "r", targetHandle: "l" };
}

function Inspector({ n, snap, byId, now }) {
  const flows = snap.edges.filter((e) => e.kind === "flow" && (e.source === n.id || e.target === n.id));
  const incoming = flows.filter((e) => e.target === n.id);
  const outgoing = flows.filter((e) => e.source === n.id);
  const row = (e, other) => {
    const o = byId[other];
    return (
      <li key={e.id} className={e.active ? "is-live" : ""}>
        <i className={`dot st-${o?.state || "unknown"}`} />
        <span className="ins-peer">{o?.label || other}</span>
        <span className="ins-what">{e.label}</span>
        {e.active ? <b className="ins-live">moving now</b> : null}
      </li>
    );
  };
  return (
    <div className="ins-body" aria-label={`${n.label} connections`}>
      <p className={`ins-state st-${n.state}`}><i />{STATE_LABEL[n.state] || n.state}</p>
      <h3 className="ins-title">{n.label}</h3>
      <p className="ins-sum">{n.summary}</p>
      <p className="ins-when">Last event {n.last_event ? fmtAgo(n.last_event, now) : "unknown"}</p>
      {incoming.length ? <><p className="ins-h">Receives from</p><ul className="ins-list">{incoming.map((e) => row(e, e.source))}</ul></> : null}
      {outgoing.length ? <><p className="ins-h">Sends to</p><ul className="ins-list">{outgoing.map((e) => row(e, e.target))}</ul></> : null}
      {!flows.length ? <p className="ins-sum">No data connections.</p> : null}
      <p className="ins-foot">Click the box for full details</p>
    </div>
  );
}

function Legend() {
  const rows = [["healthy", "Healthy"], ["running", "Running now"], ["queued", "Waiting"], ["failed", "Failed"],
    ["warning", "Needs attention"], ["not_deployed", "Not installed"]];
  return (
    <div className="ins-body">
      <h3 className="ins-title">How to read this</h3>
      <p className="ins-sum">Boxes are grouped by pipeline stage, left to right. Services sit below the stage that uses them.</p>
      <p className="ins-h">Colours</p>
      <ul className="legend-list">{rows.map(([s, t]) => <li key={s} className={`st-${s}`}><i />{t}</li>)}</ul>
      <p className="ins-h">Lines</p>
      <p className="ins-sum">Grey arrows show stage order. Blue moving lines appear only while data is actually flowing.</p>
      <p className="ins-foot">Hover a box to see what it talks to</p>
    </div>
  );
}

function Map({ snap, byId, now, selected, onSelect }) {
  const [hover, setHover] = useState(null);
  const rf = useReactFlow();
  const leaveTimer = useRef(null);
  // hover changes only when the pointer enters a different node; leaving is debounced so the brief gap
  // between a node and its tooltip/edges never toggles the edge layer (that toggling caused the flicker)
  const onEnter = useCallback((_, n) => {
    if (n.type === "stage") return;
    clearTimeout(leaveTimer.current);
    const el = document.querySelector(`.react-flow__node[data-id="${n.id}"]`);
    const r = el ? el.getBoundingClientRect() : { right: 0, top: 0 };
    setHover((h) => (h && h.id === n.id ? h : { id: n.id, x: r.right + 10, y: r.top }));
  }, []);
  const onLeave = useCallback(() => {
    clearTimeout(leaveTimer.current);
    leaveTimer.current = setTimeout(() => setHover(null), 120);
  }, []);
  useEffect(() => () => clearTimeout(leaveTimer.current), []);
  const focus = hover?.id || selected;
  const related = useMemo(() => {
    if (!focus || !snap) return null;
    const set = new Set([focus]);
    for (const e of snap.edges) {
      if (e.kind !== "flow") continue;
      if (e.source === focus) set.add(e.target);
      if (e.target === focus) set.add(e.source);
    }
    return set;
  }, [focus, snap]);

  const nodes = useMemo(() => {
    if (!snap) return [];
    const out = [];
    const mk = (n) => ({ node: n, key: JSON.stringify(n), now,
      dim: related ? !related.has(n.id) : false, lit: !!related?.has(n.id) && n.id !== focus });
    GROUPS.forEach((g, gi) => {
      const members = g.members.map((m) => byId[m]).filter(Boolean);
      const jobsInRun = members.filter((m) => m.kind === "job" && m.meta?.in_latest);
      const counts = {
        total: jobsInRun.length,
        done: jobsInRun.filter((m) => m.meta.status === "success").length,
        running: members.filter((m) => m.state === "running" && m.kind === "job").length,
        failed: jobsInRun.filter((m) => m.state === "failed").length,
      };
      const state = groupState(members);
      out.push({ id: g.id, type: "stage", position: { x: groupX(gi), y: 0 }, draggable: false, selectable: false,
        ...dims(GROUP_W, GROUP_H), style: { width: GROUP_W, height: GROUP_H }, zIndex: 0, data: { label: g.label, counts, state, key: JSON.stringify([counts, state]) } });
      g.members.forEach((m, mi) => {
        const n = byId[m];
        if (!n) return;
        out.push({ id: m, type: "job", parentId: g.id, extent: "parent", draggable: false, zIndex: 1, ...dims(CARD_W, CARD_H),
          position: { x: (GROUP_W - CARD_W) / 2, y: GROUP_HEAD + mi * (CARD_H + CARD_GAP) }, selected: m === selected, data: mk(n) });
      });
    });
    for (const id of Object.keys(RAIL)) {
      const n = byId[id];
      if (n) out.push({ id, type: "rail", position: { x: ABS[id].x, y: ABS[id].y }, draggable: false, zIndex: 1, ...dims(RAIL_W, RAIL_H),
        selected: id === selected, data: mk(n) });
    }
    return out;
  }, [snap, byId, selected, related, focus, now]);

  const edges = useMemo(() => {
    if (!snap) return [];
    const running = new Set(snap.nodes.filter((n) => n.state === "running" && n.kind === "job").map((n) => n.id));
    const out = [];
    for (let i = 0; i < GROUPS.length - 1; i++) {
      const tgt = GROUPS[i + 1];
      const live = tgt.members.some((m) => running.has(m));
      out.push({ id: `spine-${i}`, source: GROUPS[i].id, target: tgt.id, sourceHandle: "r", targetHandle: "l", type: "straight",
        animated: live, selectable: false, focusable: false, interactionWidth: 0, className: `spine ${live ? "is-live" : ""}`, zIndex: 0,
        markerEnd: { type: MarkerType.ArrowClosed, width: 16, height: 16, color: live ? "#4aa3ff" : "#4a5566" } });
    }
    for (const e of snap.edges) {
      if (e.kind !== "flow") continue;
      const touched = focus && (e.source === focus || e.target === focus);
      if (!(e.active || touched)) continue;
      out.push({ id: e.id, source: e.source, target: e.target, ...handlesFor(e.source, e.target), type: "smoothstep",
        pathOptions: { borderRadius: 10 }, animated: e.active, selectable: false, focusable: false, interactionWidth: 0, zIndex: 0,
        markerEnd: { type: MarkerType.ArrowClosed, width: 14, height: 14, color: e.active ? "#4aa3ff" : "#b7c4d6" },
        className: `dep ${e.active ? "is-live" : "is-hover"}` });
    }
    return out;
  }, [snap, focus]);

  const ref = useRef(null);
  const placed = useRef(false);
  useEffect(() => {
    if (!snap || placed.current || !ref.current) return;
    placed.current = true;
    setTimeout(() => {
      if (ref.current.clientWidth >= 1200) rf.fitBounds({ x: -16, y: -16, width: CANVAS_W + 32, height: CANVAS_H + 32 }, { padding: 0.02 });
      else rf.setViewport({ x: 12, y: 12, zoom: 0.82 });
    }, 0);
  }, [snap, rf]);

  const inspected = focus ? byId[focus] : null;
  return (
    <div className="map-wrap">
    <div className="map" ref={ref}>
      <ReactFlow nodes={nodes} edges={edges} nodeTypes={nodeTypes} edgeTypes={edgeTypes} minZoom={0.3} maxZoom={1.8} nodesDraggable={false}
        nodesConnectable={false} elementsSelectable onNodeClick={(_, n) => n.type !== "stage" && onSelect(n.id)}
        onPaneClick={() => onSelect(null)}
        onNodeMouseEnter={onEnter} onNodeMouseLeave={onLeave} proOptions={{ hideAttribution: true }} colorMode="dark">
        <Controls showInteractive={false} orientation="vertical" position="bottom-right" />
      </ReactFlow>
    </div>
    <aside className="inspector">
      {inspected ? <Inspector n={inspected} snap={snap} byId={byId} now={now} /> : <Legend />}
    </aside>
    </div>
  );
}

export default function SystemMap(props) {
  return (
    <ReactFlowProvider>
      <Map {...props} />
    </ReactFlowProvider>
  );
}
