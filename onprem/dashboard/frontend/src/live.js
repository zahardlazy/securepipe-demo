import { useEffect, useRef, useState } from "react";

// Live snapshot over SSE (/api/stream). EventSource reconnects by itself; we only report what we observe.
export function useLiveState() {
  const [snap, setSnap] = useState(null);
  const [conn, setConn] = useState("connecting");
  const [lastMsg, setLastMsg] = useState(null);
  const [skew, setSkew] = useState(0);
  const lastRef = useRef(0);

  useEffect(() => {
    const es = new EventSource("/api/stream");
    let errTimer = null;
    // the server ends each stream after 30 s on purpose; only report a problem if reconnecting takes > 4 s
    es.onopen = () => {
      clearTimeout(errTimer);
      errTimer = null;
      setConn("live");
    };
    es.onerror = () => {
      if (es.readyState === EventSource.CLOSED) {
        setConn("closed");
        return;
      }
      if (!errTimer) errTimer = setTimeout(() => setConn("reconnecting"), 4000);
    };
    es.addEventListener("state", (ev) => {
      try {
        const s = JSON.parse(ev.data);
        setSnap(s);
        // collector/GitLab timestamps use the WSL clock; measure its offset from this browser clock
        setSkew(Date.parse(s.generated_at) - Date.now());
        lastRef.current = Date.now();
        setLastMsg(lastRef.current);
        clearTimeout(errTimer);
        errTimer = null;
        setConn("live");
      } catch {
        setConn("bad data");
      }
    });
    const watchdog = setInterval(() => {
      if (lastRef.current && Date.now() - lastRef.current > 20000) setConn("stalled");
    }, 5000);
    return () => {
      clearInterval(watchdog);
      clearTimeout(errTimer);
      es.close();
    };
  }, []);

  return { snap, conn, lastMsg, skew };
}

export function useNow(intervalMs = 1000) {
  const [now, setNow] = useState(Date.now());
  useEffect(() => {
    const t = setInterval(() => setNow(Date.now()), intervalMs);
    return () => clearInterval(t);
  }, [intervalMs]);
  return now;
}

// Heavy node details are fetched on demand and refreshed when the snapshot version moves.
export function useNodeDetail(id, version) {
  const [detail, setDetail] = useState(null);
  const [error, setError] = useState(null);
  const inflight = useRef(false);
  const lastFetch = useRef(0);

  useEffect(() => {
    setDetail(null);
    setError(null);
    lastFetch.current = 0;
  }, [id]);

  useEffect(() => {
    if (!id || inflight.current) return;
    if (Date.now() - lastFetch.current < 2000 && detail?.id === id) return;
    inflight.current = true;
    lastFetch.current = Date.now();
    fetch(`/api/node/${encodeURIComponent(id)}`)
      .then((r) => (r.ok ? r.json() : Promise.reject(new Error(`HTTP ${r.status}`))))
      .then((d) => {
        setDetail(d);
        setError(null);
      })
      .catch((e) => setError(String(e.message || e)))
      .finally(() => {
        inflight.current = false;
      });
  }, [id, version]); // eslint-disable-line react-hooks/exhaustive-deps

  return { detail, error };
}
