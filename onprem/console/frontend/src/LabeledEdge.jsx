import { BaseEdge, EdgeLabelRenderer, getSmoothStepPath } from "@xyflow/react";

// dependency edge whose label lives in the HTML label layer (above nodes) instead of the SVG edge layer
export default function LabeledEdge({ id, sourceX, sourceY, targetX, targetY, sourcePosition, targetPosition, markerEnd, style, label, data }) {
  const [path, lx, ly] = getSmoothStepPath({ sourceX, sourceY, sourcePosition, targetX, targetY, targetPosition, borderRadius: 10 });
  return (
    <>
      <BaseEdge id={id} path={path} markerEnd={markerEnd} style={style} interactionWidth={0} />
      {label ? (
        <EdgeLabelRenderer>
          <div className={`elabel ${data?.live ? "is-live" : ""}`}
            style={{ transform: `translate(-50%, -50%) translate(${lx}px, ${ly}px)` }}>
            {label}
          </div>
        </EdgeLabelRenderer>
      ) : null}
    </>
  );
}
