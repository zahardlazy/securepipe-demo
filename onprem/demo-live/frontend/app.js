/* SecurePipe LIVE demo frontend.
   All rendering is driven by SSE events from the backend; every state change
   corresponds to a real command finishing. No timers, no fake progress. */

const $ = (id) => document.getElementById(id);
const btns = [...document.querySelectorAll(".action")];
const resetBtn = $("resetBtn");
const proofBtn = $("proofBtn");
const proofEl = $("proof");
let currentStatus = "READY";
let currentProof = [];

function cssClass(st) {
  if (st === "READY") return "ready";
  if (st === "SCANNING" || st === "VERIFYING") return "running";
  if (st === "BLOCKED" || st === "DENIED") return "bad";
  if (st === "ERROR") return "err";
  return "good"; // PASSED, VERIFIED, RUNNING
}
const dotClass = (st) => (["PASSED", "VERIFIED", "RUNNING"].includes(st) ? "good"
  : ["BLOCKED", "DENIED"].includes(st) ? "bad" : cssClass(st));

function render(s) {
  currentStatus = s.status;
  currentProof = Array.isArray(s.proof) ? s.proof : [];
  $("banner").className = "banner " + cssClass(s.status);
  $("bannerStatus").textContent = s.status === "ERROR" ? "ERROR" : s.status;
  $("bannerHeadline").textContent = s.headline || "";
  $("bannerDetail").textContent = s.detail || "";

  // stage rail
  document.querySelectorAll(".stage").forEach((el) => {
    el.classList.remove("active", "good", "bad");
    if (s.stage && el.dataset.stage === s.stage) el.classList.add(dotClass(s.status));
  });

  // steps
  const stepsEl = $("steps");
  stepsEl.innerHTML = "";
  (s.steps || []).forEach((st) => stepsEl.appendChild(stepLine(st)));

  // busy state
  const busy = s.status === "SCANNING" || s.status === "VERIFYING";
  btns.forEach((b) => (b.disabled = busy));
  resetBtn.disabled = busy;

  // proof
  const has = currentProof.length > 0;
  proofBtn.hidden = !has;
  if (has && !proofEl.hidden) renderProof();
}

function renderProof() {
  const lines = currentProof.map((p) => (typeof p === "string" ? p : JSON.stringify(p)));
  proofEl.textContent = lines.join("\n");
}

function stepLine(st) {
  const div = document.createElement("div");
  div.className = "step-line";
  if (st.status === "start") {
    div.classList.add("running");
    div.textContent = `[${st.tool}] running…`;
  } else {
    const mark = st.ok ? "✓" : "✗";
    const cls = st.ok ? "ok" : "fail";
    div.innerHTML = `<span class="${cls}">${mark}</span> [${st.tool}] ${st.summary || ""} <span class="${cls}">(${st.seconds}s)</span>`;
  }
  return div;
}

function onEvent(ev) {
  if (ev.type === "state") return render(ev.state);
  if (ev.type === "step") {
    // append live step under the banner
    const stepsEl = $("steps");
    const line = stepLine(ev);
    if (ev.status === "start") {
      const prev = stepsEl.querySelector(".running");
      if (prev) prev.remove();
      line.classList.add("running");
    }
    stepsEl.appendChild(line);
  }
  if (ev.type === "result" && (ev.status === "BLOCKED" || ev.status === "DENIED" || ev.status === "ERROR")) {
    flash();
  }
}

function flash() {
  const b = $("banner");
  b.animate(
    [{ transform: "scale(1)" }, { transform: "scale(1.015)" }, { transform: "scale(1)" }],
    { duration: 260, iterations: 1 }
  );
}

async function post(url, body) {
  try {
    const r = await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body || {}),
    });
    if (r.status === 409) return; // busy — ignore
    return await r.json();
  } catch (e) {
    console.error(e);
  }
}

btns.forEach((b) =>
  b.addEventListener("click", () => {
    proofEl.hidden = true;
    post("/api/action", { action: b.dataset.action });
  })
);
resetBtn.addEventListener("click", () => {
  proofEl.hidden = true;
  post("/api/reset", {});
});
proofBtn.addEventListener("click", () => {
  proofEl.hidden = !proofEl.hidden;
  renderProof();
});

// SSE — falls back to polling /api/state if the stream drops
function connect() {
  const es = new EventSource("/api/events");
  es.onmessage = (m) => {
    try { onEvent(JSON.parse(m.data)); } catch (e) { /* ignore bad frames */ }
  };
  es.onerror = () => {
    es.close();
    setTimeout(connect, 1500);
    fetch("/api/state")
      .then((r) => r.json())
      .then(render)
      .catch(() => {});
  };
}
connect();

// initial state fetch in case SSE is slow
fetch("/api/state").then((r) => r.json()).then(render).catch(() => {});
