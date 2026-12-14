// Step 2 of the demo video: draw it, picture by picture, at 60 a second, from take-P/take.json (capture.js).
// Nothing is screen-recorded: the time of every movement, keystroke and sound is decided here, so a busy machine
// makes the drawing slower, never the video. Writes part-P.mp4 (no sound yet), events-P.json and cards-P.json.
//   node film.js P        (/w: this folder, /onprem: onprem/, /out: onprem/tmp/video)
const { chromium } = require('playwright');
const fs = require('fs');
const os = require('os');
const { spawn, execFileSync } = require('child_process');

const P = process.argv[2], OUT = '/out', DIR = `${OUT}/take-${P}`, FPS = 60;
const steps = JSON.parse(fs.readFileSync(`${DIR}/take.json`));
// as runner.py names them: mallory is root on machine 2 in the attack, and on her own machine for AWS
const WHO = ['dev', 'rev', 'atk', 'ops'], PROMPT = { dev: 'dev1@laptop', rev: 'reviewer1@office', atk: P === 'attack' ? 'root@sp-node-m2' : 'mallory@unknown', ops: 'oncall@ops01' };
const prompt = (w) => `\x1b[1;32m${PROMPT[w]}\x1b[0m ${PROMPT[w].startsWith('root@') ? '#' : '$'} `;
const SLOW = { intro: 1.4, part: 1.4, end: 1 };     // the cards play their motion this much slower

// ---------------- the timeline ----------------
let T = 0, seed = 7;
const rand = () => (seed = (seed * 48271) % 2147483647) / 2147483647;
const events = [], cards = [];
const sound = (kind, at = T) => events.push([+at.toFixed(3), kind]);
const track = (v) => { const k = [[0, v]]; return { set: (x, at = T) => k.push([at, x]), at: (t) => { let r = k[0][1]; for (const [a, x] of k) { if (a > t) break; r = x; } return r; }, last: () => k[k.length - 1][1], keys: k }; };
const layer = track(null), cap = track(''), tag = track(null), stepped = track([0, '']), img = track(''), ffc = track(null);
const zoom = track(null), focus = track(null), marked = track(null), cursor = track(null), ring = track(null);
const writes = Object.fromEntries(WHO.map((w) => [w, []])), written = Object.fromEntries(WHO.map((w) => [w, track(0)]));
const put = (w, x, at = T) => { writes[w].push(x); written[w].set(writes[w].length, at); };
const ease = (p) => (p < 0.5 ? 4 * p * p * p : 1 - (-2 * p + 2) ** 3 / 2);
const clamp = (p) => Math.min(1, Math.max(0, p));
const view = (k, x, y) => (k === 1 ? [1, 0, 0] : [k, Math.min(0, Math.max(1920 * (1 - k), 960 - x * k)), Math.min(0, Math.max(948 * (1 - k), 474 - y * k))]);
let zk = 1;
const zoomTo = (k, x = 960, y = 474) => {
  if (k === zk) return;
  sound(k > zk ? 'zoomin' : 'zoomout'); const from = zoom.last() ? zoom.last().to : [1, 0, 0];
  zoom.set({ from, to: view(k, x, y), a: T }); zk = k; T += 0.9;
};
const unfocus = () => { if (focus.last()?.on) focus.set({ ...focus.last(), on: false, a: T }); };
const unmark = () => { if (marked.last()?.on) marked.set({ ...marked.last(), on: false, at: T }); };   // `a`, `b`: the framed text

// a wait of `real` seconds: how long it plays, and how real time maps into it: steady, then slowing over the
// last tenth, so the moment the result lands is seen at nearly normal speed
const played = (real) => (real <= 3 ? real : Math.max(2.5, Math.min(5, 0.3 * real)));
const warp = (real, d) => (x) => {
  if (real <= d) return x;
  const E = Math.min(1.2, 0.4 * d), e = 0.1 * real, k = (d - E) / (real - e), q = Math.min(1, (k * e) / E);
  if (x <= real - e) return k * x;
  const u = (x - (real - e)) / e; return d - E + E * (q * u + (1 - q) * u * u);
};
const fastForward = (real, d) => {
  if (real <= d) return;
  sound('ff'); const map = warp(real, d), a = T;
  // the clock shows the real seconds: the inverse of the map
  ffc.set((t) => { let lo = 0, hi = real; for (let i = 0; i < 30; i++) { const m = (lo + hi) / 2; if (map(m) < t - a) lo = m; else hi = m; } return lo; }, a);
  ffc.set(null, a + d);
};

// `still`: seconds of holding since the picture last changed, never more than 2.4; `landed`: a result has just
// appeared, so its frame, tag and sound come in the same picture
let still = 0, landed = false, tagged = -9;
// time to read a Vietnamese caption while also watching the picture: 1.2 s to find the line, then at most 11
// characters a second. The picture holds still meanwhile: a result or a log is meant to be looked at.
// A page opened by a click (the log) stays 5 s.
const READ0 = 1.2, CPS = 11, CLICKED = 5;
// what matters stands still for STILL s, never longer: a zoom that lands on its frame, a framed terminal line, a
// result (a tag), a page opened by a click. Holds that start at the same moment overlap; they do not add up.
const STILL = 5, LOOKED = STILL, MARKED = STILL, RESULT = STILL;
let capAt = 0, capNeed = 0, clickAt = -99, holdUntil = 0;
const read = (leaving) => { T = Math.max(T, capAt + capNeed, leaving ? clickAt + CLICKED : 0); if (leaving) clickAt = -99; };
const text = (chunks, n) => chunks.slice(0, n + 1).map((c) => Buffer.from(c[1], 'base64').toString()).join('').replace(/\x1b\][^\x07]*\x07|\x1b\[[0-9;?]*[A-Za-z]|[\r\n]/g, '');
for (const [i, s] of steps.entries()) {
  const next = steps[i + 1];
  // nothing moves before what was just shown (a zoomed frame, a result) has been looked at; a caption may still come
  if (!['mark', 'tag', 'hold', 'step', 'unmark', 'cap'].includes(s.t)) T = Math.max(T, holdUntil);
  if (!['hold', 'step', 'unmark', 'unzoom'].includes(s.t)) still = 0;
  if (!['mark', 'tag', 'cap'].includes(s.t)) landed = false;
  if (s.t === 'card' || s.t === 'click' || (s.t === 'show' && layer.last()?.id !== s.id)) read(true);
  else if (s.t === 'cap' && s.text !== cap.last()) read(false);
  if (s.t === 'card') {
    const c = s.card, len = c.kind === 'intro' ? s.s : s.s + 0.35;
    unfocus(); unmark();
    if (c.kind === 'end') T -= 0.65;     // the card's first moments are dark: they look like part of the last hold
    if (cards.length && T - cards[cards.length - 1].end < 0.01) T += 0.7;     // two cards in a row: one leaves, then the next comes
    cards.push({ kind: c.kind, n: c.n, data: { ...c }, start: T, end: T + len });
    if (c.kind === 'end') sound('card');
    T += len;
  } else if (s.t === 'show') {
    unmark(); unfocus();
    const prev = layer.last(), next = s.id;
    if (prev?.id !== next) {
      const hidden = cards.length && T - cards[cards.length - 1].end < 0.01;     // behind a card: no sound
      layer.set({ id: next, a: hidden ? T - 0.35 : T }, hidden ? T - 0.35 : T);     // behind a card: already there when the card leaves
      if (prev && !hidden) sound(next === 'web' ? 'termclose' : 'termopen');
      if (next === 'web') { cursor.set({ from: [1896, 900], to: [1896, 900], a: T }); } else cursor.set(null);
      if (next !== 'web') tag.set(null);
      if (!hidden && steps[i + 1]?.t !== 'tag') T += 0.1;
    }
  } else if (s.t === 'shot') {
    img.set(`file://${DIR}/${s.f}`);
  } else if (s.t === 'clear') {
    put(s.who, null); put(s.who, prompt(s.who));
  } else if (s.t === 'term') {
    const w = s.who;
    unmark(); T += 0.3;
    // quick and even: about 28 characters a second, a long command in at most about 2.2 s
    const per = Math.min(0.035, 2.2 / s.cmd.length);
    for (const ch of s.cmd) { put(w, ch); sound('key'); T += per * (0.75 + 0.5 * rand()); }
    T += 0.25; sound('enter');
    const last = s.chunks.length ? s.chunks[s.chunks.length - 1][0] : 0;
    // the result, when the direction after this command frames a line of it: the fast forward ends on that line
    let hit = -1;
    if (next?.t === 'mark') { hit = s.chunks.findIndex((_, n) => text(s.chunks, n).includes(next.a)); }
    const result = hit < 0 ? last : s.chunks[hit][0], d = played(result), map = warp(result, d), a = T;
    const rest = last - result, tail = Math.min(rest, 1.5);
    fastForward(result, d);
    const when = (at) => a + (at <= result ? (result <= d ? at : map(at)) : Math.min(result, d) + ((at - result) / rest) * tail);
    for (const [at, b] of s.chunks) put(w, { b }, when(at));
    T = a + Math.min(result, d) + tail;
    landed = true;
    if (hit >= 0 && tail > 0) {            // the rest of the output follows under the tag
      marked.set({ who: w, a: next.a, b: next.b, on: true, at: a + Math.min(result, d) }); sound('mark', a + Math.min(result, d)); holdUntil = Math.max(holdUntil, a + Math.min(result, d) + MARKED);
      const tg = steps[i + 2]; if (tg?.t === 'tag') { tag.set([tg.kind, tg.text], a + Math.min(result, d)); sound(tg.kind, a + Math.min(result, d)); tg.done = true; holdUntil = Math.max(holdUntil, a + Math.min(result, d) + RESULT); }
      next.done = true;
    }
  } else if (s.t === 'wait') {
    // a console wait: its screenshots at their own moments, played faster
    const real = s.seconds, d = played(real), map = warp(real, d), a = T;
    unfocus(); zoomTo(1);
    const b = T; fastForward(real, d);
    // the last picture has the result: it lands exactly when the fast forward ends
    const end = b + (new Set(s.shots.map((x) => x[1])).size === 1 ? Math.min(real, 1.2) : Math.min(real, d));     // nothing moves: do not sit on it
    // never later than the end: a picture set after the next step's would hide it (the track is read in order)
    for (const [at, f] of s.shots) img.set(`file://${DIR}/${f}`, Math.min(end, b + (real <= d ? at : map(at))));
    T = end;
    img.set(`file://${DIR}/${s.shots[s.shots.length - 1][1]}`);
    void a;
  } else if (s.t === 'cap') {
    if (s.text !== cap.last()) { capAt = T; capNeed = s.text ? Math.min(STILL, READ0 + s.text.length / CPS) : 0; }
    cap.set(s.text); if (T - tagged > 0.5) tag.set(null);
  } else if (s.t === 'tag') {
    if (!s.done) { tag.set([s.kind, s.text]); sound(s.kind); holdUntil = Math.max(holdUntil, T + RESULT); }
    tagged = T;
  } else if (s.t === 'hold') {
    T += s.s;
  } else if (s.t === 'step') {
    stepped.set([s.n, s.name]);
  } else if (s.t === 'look') {
    const [x, y, w, h] = s.box;
    if (T - tagged < 0.1) T += 0.8;     // the result first, then where to look
    zoomTo(s.k, x + w / 2, y + h / 2);
    focus.set({ box: s.box, on: true, a: T }); sound('focus'); T += 0.5; holdUntil = Math.max(holdUntil, T + LOOKED);
  } else if (s.t === 'unzoom') {
    unfocus(); zoomTo(1);
  } else if (s.t === 'click') {
    const from = cursor.last()?.to || [1896, 900];
    cursor.set({ from, to: [s.x, s.y], a: T }); T += 0.9;
    sound('click'); ring.set({ x: s.x, y: s.y, a: T }); T += 0.6; clickAt = T;
  } else if (s.t === 'mark') {
    if (!s.done) { T += landed ? 0 : 0.15; marked.set({ who: s.who, a: s.a, b: s.b, on: true, at: T }); sound('mark'); T += landed ? 0 : 0.3; holdUntil = Math.max(holdUntil, T + MARKED); }
  } else if (s.t === 'unmark') {
    unmark();
  } else throw new Error(`unknown step ${s.t}`);
  // moving off a zoomed page before the next one
  if (s.t === 'show' && s.id !== 'web') { zoom.set(null); zk = 1; }
}
const seconds = T;

// ---------------- the state of one picture ----------------
const fade = (o, t, d = 0.3) => (o.on ? clamp((t - (o.at ?? o.a)) / d) : 1 - clamp((t - o.a) / d));
function state(t) {
  const l = layer.at(t), layers = {};
  if (l) layers[l.id] = 1;
  const z = zoom.at(t), f = focus.at(t), m = marked.at(t), c = cursor.at(t), r = ring.at(t), ff = ffc.at(t);
  const q = z ? ease(clamp((t - z.a) / 0.9)) : 0, cq = c ? ease(clamp((t - c.a) / 0.8)) : 0, rp = r ? (t - r.a) / 0.5 : 2;
  const card = cards.findLastIndex((x) => t >= x.start - (x.kind === 'intro' ? 0 : 0.35) && t < x.end + 0.35);
  let shown = null;
  if (card >= 0) {
    const x = cards[card], k = SLOW[x.kind], inn = x.start === 0 ? 1 : clamp((t - x.start + 0.35) / 0.35);
    shown = { id: card, data: { ...x.data, dur: (x.end - x.start + 0.35) / k }, at: Math.max(0, t - x.start) / k, o: +Math.min(inn, 1 - clamp((t - x.end) / 0.35)).toFixed(3),
      text: x.kind === 'end' ? 1 : +(1 - clamp((t - x.end + 0.3) / 0.3)).toFixed(3) };     // its words leave before its backdrop does
  }
  return {
    layers, cap: cap.at(t), tag: tag.at(t), step: stepped.at(t), img: img.at(t), ff: ff ? +ff(t).toFixed(1) : null,
    terms: Object.fromEntries(WHO.map((w) => [w, written[w].at(t)])),
    zoom: z ? z.from.map((v, i) => +(v + (z.to[i] - v) * q).toFixed(4)) : [1, 0, 0],
    focus: f && fade(f, t) > 0 ? { box: f.box, o: +fade(f, t).toFixed(3) } : null,
    mark: m && fade(m, t) > 0 && l?.id === m.who ? { who: m.who, a: m.a, b: m.b, o: +fade(m, t).toFixed(3) } : null,
    cursor: l?.id === 'web' && c ? c.from.map((v, i) => +(v + (c.to[i] - v) * cq).toFixed(1)) : null,
    ring: rp >= 0 && rp < 1 ? [r.x, r.y, +rp.toFixed(3)] : null,
    card: shown,
  };
}

// ---------------- the drawing ----------------
const total = Math.round(seconds * FPS);
async function segment(browser, from, to, file) {
  const page = await browser.newPage({ viewport: { width: 1920, height: 1080 } });
  page.on('pageerror', (e) => console.error(e.message));
  await page.goto('file:///w/film.html', { waitUntil: 'load' });
  // in the attack the red terminal is machine 2 itself (root on it); for AWS it is the attacker's own machine
  if (P === 'attack') await page.evaluate(() => { document.querySelector('#atk h2').textContent = 'Máy 2 · sp-node-m2 · VLAN 200 (đã bị chiếm)'; });
  await page.evaluate(() => window.ready());
  const cdp = await page.context().newCDPSession(page);
  const enc = spawn('ffmpeg', ['-v', 'error', '-y', '-f', 'image2pipe', '-framerate', String(FPS), '-i', '-', '-c:v', 'libx264', '-crf', '18', '-preset', 'medium',
    '-pix_fmt', 'yuv420p', '-threads', '2', file], { stdio: ['pipe', 'inherit', 'inherit'] });
  const closed = new Promise((r) => enc.on('close', r));
  let key = '', pic = null;
  for (let n = from; n < to; n++) {
    const s = state(n / FPS), k = JSON.stringify(s);
    if (k !== key) {                  // an unchanged picture is used again
      await page.evaluate(([x, w]) => window.draw(x, w), [s, writes]);
      // two animation frames: what was set is painted
      await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
      pic = Buffer.from((await cdp.send('Page.captureScreenshot', { format: 'jpeg', quality: 95, optimizeForSpeed: true })).data, 'base64');
      key = k;
    }
    if (!enc.stdin.write(pic)) await new Promise((r) => enc.stdin.once('drain', r));
  }
  enc.stdin.end();
  if (await closed) throw new Error('encoding failed');
  await page.close();
}

(async () => {
  const workers = Math.min(8, Math.max(1, os.cpus().length >> 1)), size = Math.ceil(total / workers);
  console.log(`${seconds.toFixed(1)} s, ${total} pictures, ${workers} at a time`);
  const browser = await chromium.launch({ args: ['--allow-file-access-from-files'] });
  const parts = [...Array(workers).keys()].map((i) => [i * size, Math.min(total, (i + 1) * size), `/tmp/seg-${i}.mp4`]).filter(([a, b]) => b > a);
  await Promise.all(parts.map((p) => segment(browser, ...p)));
  await browser.close();
  fs.writeFileSync('/tmp/segs.txt', parts.map((p) => `file ${p[2]}`).join('\n'));
  execFileSync('ffmpeg', ['-v', 'error', '-y', '-f', 'concat', '-safe', '0', '-i', '/tmp/segs.txt', '-c', 'copy', '-movflags', '+faststart', `${OUT}/part-${P}.mp4`]);
  fs.writeFileSync(`${OUT}/events-${P}.json`, JSON.stringify({ seconds: +seconds.toFixed(3), events: events.sort((a, b) => a[0] - b[0]) }));
  // the beats of each card's motion, for the sounds (sfx.py) and the chapters (chapters.js)
  const b2 = await chromium.launch(), pg = await b2.newPage();
  await pg.goto('file:///w/cards.html');
  const scaled = (x, k) => (typeof x === 'number' ? +(x * k).toFixed(3) : Array.isArray(x) ? x.map((y) => scaled(y, k)) : x && typeof x === 'object' ? Object.fromEntries(Object.entries(x).map(([n, y]) => [n, scaled(y, k)])) : x);
  const beats = [];
  for (const c of cards) {
    const B = await pg.evaluate((x) => { window.build(x); return window.B; }, { ...c.data, dur: 5 });
    beats.push({ kind: c.kind, n: c.n, start: +c.start.toFixed(3), end: +c.end.toFixed(3), beats: scaled(B, SLOW[c.kind]) });
  }
  await b2.close();
  fs.writeFileSync(`${OUT}/cards-${P}.json`, JSON.stringify(beats));
  // when each caption, tag and window appears: the timings the spoken script is written against
  const at = (tr) => tr.keys.map(([t, x]) => [+t.toFixed(2), x]);
  fs.writeFileSync(`${OUT}/caps-${P}.json`, JSON.stringify({ cap: at(cap), tag: at(tag), layer: at(layer) }));
  console.log(JSON.stringify({ take: P, seconds: +seconds.toFixed(1) }));
})().catch((e) => { console.error('FAILED', e.message); process.exit(1); });
