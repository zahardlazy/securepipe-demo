export const STATE_LABEL = {
  healthy: "Healthy",
  running: "Running",
  failed: "Failed",
  warning: "Warning",
  unknown: "Unknown",
  queued: "Queued",
  not_deployed: "Not deployed",
};

export function shortDigest(d) {
  if (!d) return null;
  const hex = d.includes(":") ? d.split(":")[1] : d;
  return hex.slice(0, 12);
}

export function digestHue(d) {
  if (!d) return null;
  const hex = d.includes(":") ? d.split(":")[1] : d;
  return parseInt(hex.slice(0, 6), 16) % 360;
}

export function digestStyle(d) {
  const h = digestHue(d);
  if (h === null) return undefined;
  return { "--dh": h };
}

export function fmtDuration(sec) {
  if (sec === null || sec === undefined) return "–";
  const s = Math.max(0, Math.round(sec));
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m ${String(s % 60).padStart(2, "0")}s`;
  return `${Math.floor(m / 60)}h ${String(m % 60).padStart(2, "0")}m`;
}

export function elapsedSince(iso, now) {
  if (!iso) return null;
  return (now - new Date(iso).getTime()) / 1000;
}

export function fmtAgo(iso, now) {
  if (!iso) return "–";
  const s = elapsedSince(iso, now);
  if (s < 5) return "just now";
  if (s < 60) return `${Math.round(s)}s ago`;
  if (s < 3600) return `${Math.round(s / 60)}m ago`;
  if (s < 86400) return `${Math.round(s / 3600)}h ago`;
  return `${Math.round(s / 86400)}d ago`;
}

export function fmtTime(iso) {
  if (!iso) return "–";
  const d = new Date(iso);
  return d.toLocaleString(undefined, {
    month: "short", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit",
  });
}

export function jobState(status, allowFailure) {
  if (status === "success") return "healthy";
  if (status === "failed") return allowFailure ? "warning" : "failed";
  if (status === "running") return "running";
  if (["pending", "created", "preparing", "waiting_for_resource"].includes(status)) return "queued";
  if (["skipped", "canceled", "canceling", "manual", "scheduled"].includes(status)) return "warning";
  return "unknown";
}

export const SEVERITY_ORDER = [
  "CRITICAL", "Critical", "ERROR", "HIGH", "High", "WARNING", "MEDIUM", "Medium", "LOW", "Low", "INFO", "Info",
  "UNKNOWN",
];

export function sevClass(s) {
  const k = String(s).toLowerCase();
  if (k === "critical" || k === "error") return "sev-crit";
  if (k === "high") return "sev-high";
  if (k === "medium" || k === "warning") return "sev-med";
  return "sev-low";
}
