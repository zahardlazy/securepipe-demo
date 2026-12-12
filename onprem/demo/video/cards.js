// Title cards for one take of the demo video: the intro, the five part cards and the end card, drawn by
// cards.html and laid over the recorded card with a short cross-fade. The moments come from events-<take>.json
// (what the stage logged), so a card covers exactly the time the recorder showed one. Writes cards-<take>.json
// with the beats of the motion, for the sounds (sfx.py). Runs in the recorder container:
//   PART=build node cards.js     (/w: this folder, /onprem: onprem/, /out: onprem/tmp/video)
const { chromium } = require('playwright');
const fs = require('fs');
const { execFileSync } = require('child_process');

const PART = process.env.PART || 'build', OUT = '/out', FPS = 30, LEAD = 0.35, TAIL = 0.65, FADE = 0.35;   // TAIL: the filmed card fades for .3 s after it ends; ours fades after that
// the intro and the part cards play their motion this much slower (smooth.py also holds them longer)
const SLOW = { intro: 1.4, part: 1.4, end: 1 };
const scaled = (x, k) => (typeof x === 'number' ? +(x * k).toFixed(3) : Array.isArray(x) ? x.map((y) => scaled(y, k)) : x && typeof x === 'object' ? Object.fromEntries(Object.entries(x).map(([n, y]) => [n, scaled(y, k)])) : x);
const TEXT = {
  intro: { title: 'SecurePipe', text: 'From a developer\'s push to a running release, and what happens when an attacker gets in', team: 'TEAM C1NE.10' },
  1: ['A developer pushes vulnerable code', 'An old library slips into the new version. Will the pipeline catch it?'],
  2: ['Fix, review and release', 'Clean code has to go all the way to production.'],
  3: ['An attacker gets in', 'They have the registry password and can run commands on the cluster.'],
  4: ['Incident response', 'Remove the fake image, close the way in, then try the attack again.'],
  5: ['The same on AWS', 'The same signed image and the same rules, on Amazon ECS in Sydney.'],
};
const ev = JSON.parse(fs.readFileSync(`${OUT}/events-${PART}.json`));
const R = JSON.parse(fs.readFileSync(`${OUT}/result.json`));

// which cards this take has, in the order the recorder showed them
const starts = ev.events.filter(([, k]) => k === 'card').map(([t]) => t);
// a card set just before filming started was logged before the first frame (older takes): it is at 0
const firstShow = ev.events.find(([, k]) => k === 'show')?.[0] ?? Infinity;
const kinds = PART === 'build' ? [1, 2] : PART === 'attack' ? [3, 4] : process.env.NO_AWS ? ['end'] : [5, 'end'];
if (starts.length + 1 === kinds.length && firstShow < (starts[0] ?? Infinity)) starts.unshift(0);
// the intro card, when filming starts within a second of it, is logged at 0: the intro is built below, not here
if (PART === 'build' && starts.length === kinds.length + 1 && starts[0] < 0.5) starts.shift();
if (kinds.length !== starts.length) throw new Error(`take ${PART}: ${starts.length} cards logged, ${kinds.length} expected`);
const after = (t) => ev.events.find(([u, k]) => u > t + 0.05 && (k === 'show' || k === 'card'))?.[0] ?? ev.seconds;
const sec = (s) => (s < 60 ? { n: s, unit: 's' } : { v: `${Math.floor(s / 60)}<small>min</small> ${s % 60}<small>s</small>` });
const cards = kinds.map((k, i) => {
  const start = starts[i], end = after(start);
  if (k === 'end') {
    const stats = [{ n: Number(R.blockedIn), dec: 1, unit: 's', k: 'Fake image blocked in' }, { ...sec(R.reported), k: 'On-call notified after' },
      { ...sec(R.total), k: 'From block to resolved' }, { n: R.probe.ok, unit: `/${R.probe.ok}`, k: 'App answered during the attack' }];
    if (kinds.includes(5)) stats.push({ v: 'Blocked', k: 'The fake image on AWS too' });
    return { kind: 'end', start, end, stats };
  }
  return { kind: 'part', n: k, title: TEXT[k][0], text: TEXT[k][1], start, end };
});
if (PART === 'build') cards.unshift({ kind: 'intro', ...TEXT.intro, start: 0, end: starts[0] });

(async () => {
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1920, height: 1080 } });
  await page.goto('file:///w/cards.html');
  await page.evaluate(() => Promise.all(['800 112px "GitLab Sans"', '500 36px "GitLab Sans"'].map((f) => document.fonts.load(f))));
  if (process.env.PREVIEW) { // a few stills of each card, to look at the design
    for (const [i, c] of cards.entries()) {
      await page.evaluate((x) => window.build(x), { ...c, dur: c.end - c.start + 0.65 });
      for (const t of process.env.PREVIEW.split(',').map(Number)) { await page.evaluate((x) => window.seek(x), t); await page.screenshot({ path: `${OUT}/preview-${PART}-${i}-${t}.png` }); }
    }
    await browser.close(); return;
  }
  const beats = [];
  for (const [i, c] of cards.entries()) {
    const from = Math.max(0, c.start - LEAD), to = Math.min(ev.seconds, c.end + TAIL), dir = `/tmp/card-${i}`;
    fs.rmSync(dir, { recursive: true, force: true }); fs.mkdirSync(dir);
    const k = SLOW[c.kind] || 1;
    await page.evaluate((x) => window.build(x), { ...c, dur: (to - from) / k });
    beats.push({ kind: c.kind, n: c.n, start: c.start, end: c.end, beats: scaled(await page.evaluate(() => window.B), k) });
    const frames = Math.round((to - from) * FPS);
    for (let f = 0; f < frames; f++) {
      await page.evaluate((t) => window.seek(t), (from + f / FPS - c.start) / k);
      await page.screenshot({ path: `${dir}/${String(f).padStart(5, '0')}.jpg`, type: 'jpeg', quality: 93 });
    }
    execFileSync('ffmpeg', ['-v', 'error', '-y', '-framerate', String(FPS), '-i', `${dir}/%05d.jpg`, '-c:v', 'libx264', '-crf', '16', '-pix_fmt', 'yuv420p', `/tmp/card-${i}.mp4`]);
    fs.rmSync(dir, { recursive: true, force: true });
    Object.assign(c, { from, to });
    console.log(`card ${c.kind}${c.n || ''}: ${from.toFixed(2)}-${to.toFixed(2)} s, ${frames} frames`);
  }
  await browser.close();
  fs.writeFileSync(`${OUT}/cards-${PART}.json`, JSON.stringify(beats));

  // lay the cards over the take; the take as recorded stays in part-<take>.raw.mp4, so this can run again
  const raw = `${OUT}/part-${PART}.raw.mp4`, part = `${OUT}/part-${PART}.mp4`;
  if (!fs.existsSync(raw)) fs.copyFileSync(part, raw);
  const args = ['-v', 'error', '-y', '-i', raw], chain = [];
  let last = '0:v';
  cards.forEach((c, i) => {
    args.push('-i', `/tmp/card-${i}.mp4`);
    const d = c.to - c.from, fin = c.from > 0 ? `fade=t=in:st=0:d=${FADE}:alpha=1,` : '';
    chain.push(`[${i + 1}:v]format=yuva420p,${fin}fade=t=out:st=${(d - FADE).toFixed(3)}:d=${FADE}:alpha=1,setpts=PTS-STARTPTS+${c.from.toFixed(3)}/TB[c${i}]`);
    chain.push(`[${last}][c${i}]overlay=eof_action=pass:enable='between(t,${c.from.toFixed(3)},${c.to.toFixed(3)})'[v${i}]`);
    last = `v${i}`;
  });
  args.push('-filter_complex', chain.join(';'), '-map', `[${last}]`, '-map', '0:a?', '-c:a', 'copy', '-c:v', 'libx264', '-crf', '18', '-preset', 'medium',
    '-pix_fmt', 'yuv420p', '-movflags', '+faststart', `${OUT}/part-${PART}.c.mp4`);
  execFileSync('ffmpeg', args);
  fs.renameSync(`${OUT}/part-${PART}.c.mp4`, part);
  console.log(`cards laid over ${part}`);
})().catch((e) => { console.error('FAILED', e.message); process.exit(1); });
