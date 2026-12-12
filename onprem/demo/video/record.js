// Records the demo: what people type in their terminals, and what the console shows because of it.
// Runs in the recorder container; runner.py (host) runs the commands. Nothing on screen is simulated.
const { chromium } = require('playwright');
const fs = require('fs');

const HOST = 'http://127.0.0.1:18097', APP = 'http://127.0.0.1:18095', OUT = '/out/frames';
const get = async (u) => { const r = await fetch(u); if (!r.ok) throw new Error(`${u}: ${r.status}`); return r.json(); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const seconds = (a, b) => Math.round((new Date(b) - new Date(a)) / 1000);
const human = (s) => (s < 60 ? `${s} s` : `${Math.floor(s / 60)} min ${s % 60} s`);

(async () => {
  fs.rmSync(OUT, { recursive: true, force: true }); fs.mkdirSync(OUT, { recursive: true });
  const browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1920, height: 1080 }, timezoneId: 'Asia/Ho_Chi_Minh', locale: 'en-GB', colorScheme: 'dark' });
  const cdp = await page.context().newCDPSession(page);
  const frames = [], fast = [];
  cdp.on('Page.screencastFrame', (f) => {
    const name = `${String(frames.length).padStart(6, '0')}.jpg`;
    fs.writeFileSync(`${OUT}/${name}`, Buffer.from(f.data, 'base64')); frames.push([name, f.metadata.timestamp]);
    cdp.send('Page.screencastFrameAck', { sessionId: f.sessionId }).catch(() => {});
  });
  const roll = (on) => (on ? cdp.send('Page.startScreencast', { format: 'jpeg', quality: 95 }) : cdp.send('Page.stopScreencast'));
  await page.goto(HOST);
  await page.addStyleTag({ path: '/opt/node_modules/@xterm/xterm/css/xterm.css' });
  await page.addScriptTag({ path: '/opt/node_modules/@xterm/xterm/lib/xterm.js' });
  const S = (fn, ...a) => page.evaluate(([f, x]) => window.S[f](...x), [fn, a]);
  await S('terms');
  const app = () => page.frames().find((f) => f.url().startsWith(APP));
  const main = (fn) => app().evaluate(fn);
  const open = async (hash) => {
    await S('zoom', 0, 0, 1);
    if (!app()) { await page.evaluate((u) => { document.querySelector('#app').src = u; }, `${APP}/#/${hash}`); await sleep(4000); } else { await app().evaluate((h) => { location.hash = h; }, `#/${hash}`); await sleep(700); }
  };
  const centre = async (loc) => { const b = await loc.boundingBox(); return [b.x + b.width / 2, b.y + b.height / 2]; };
  const click = async (loc) => {
    await S('zoom', 0, 0, 1); await sleep(900);
    await loc.waitFor(); const [x, y] = await centre(loc);
    await S('cursor', x, y); await sleep(1000); await S('click', x, y); await page.mouse.move(x, y); await page.mouse.click(x, y); await sleep(900);
  };
  // zoom on a thing, then frame it: the viewer knows where to look
  const look = async (loc, k = 1.3) => { const b = await loc.boundingBox(); await S('zoom', b.x + b.width / 2, b.y + b.height / 2, k); await sleep(1000); await S('focus', b.x, b.y, b.width, b.height); };
  const say = async (text, ms = 5000) => { await S('cap', text); await sleep(ms); };
  const run = (who, name, arg) => get(`${HOST}/run/${who}/${name}${arg ? `/${arg}` : ''}`);
  const desk = async (who) => { await S('mark'); await run(who, 'clear'); await sleep(1100); await S('show', who); };
  const part = async (n, title, text) => { await S('step', n, ''); await S('cap', ''); await S('card', `<p class="n">Part ${n} of 5</p><h1>${title}</h1><p>${text}</p>`); await sleep(5000); };
  const mark = async (...a) => { await sleep(300); if (!(await S('mark', ...a))) throw new Error(`not on the screen: ${a.slice(1).join(' .. ')}`); };
  const ask = (name, arg) => get(`${HOST}/ask/${name}${arg ? `/${arg}` : ''}`);
  const must = (ok, what) => { if (!ok) throw new Error(`not as expected: ${what}`); console.log('ok', what); };
  // a real wait, filmed in full and played in `play` seconds under a "fast forward" sign
  // `shown`, when given, tells when the result is on screen: the fast forward ends there, not when `until` returns
  const wait = async (play, until, shown) => {
    await S('ff', true); await sleep(400); const a = Date.now() / 1000;
    // one picture every two seconds: filming a whole pipeline slows the pipeline itself down
    await roll(false); let done = false, seen = null; const job = until().finally(() => { done = true; });
    const shot = async () => { const name = `${String(frames.length).padStart(6, '0')}.jpg`; fs.writeFileSync(`${OUT}/${name}`, await page.screenshot({ type: 'jpeg', quality: 95 })); frames.push([name, Date.now() / 1000]); };
    while (!done) {
      await shot();
      for (let k = 0; k < 8 && !done; k++) {
        if (shown && seen === null && await shown().catch(() => false)) { seen = Date.now() / 1000; await S('ff', false); await shot(); }
        await sleep(250);
      }
    }
    const r = await job; const end = Date.now() / 1000; await roll(true); const b = seen ?? end;
    // played in at most `play` and at most 4.5 s, slowing down at the end (at() below)
    const d = Math.min(play, Math.max(2, Math.min(4.5, 0.3 * (b - a))));
    if (b - a > d) fast.push([a, b, d, true]);
    if (end - b > 1.5) fast.push([b + 1.2, end, 0.3]);   // the result is on screen: the rest of the wait is cut short
    await sleep(300); await S('ff', false); return r;
  };
  // the console's latest pipeline shows the final state of the pipeline being waited for
  const watching = {};
  const settled = async () => { const t = await hero().innerText(); return !!watching.id && t.includes(`#${watching.id}`) && /^(Passed|Failed)\b/.test(t.trim()); };
  const finished = (what, arg) => async () => {
    for (let i = 0; i < 400; i++) { const r = await ask(what, arg).catch(() => ({})); if (r.pipeline?.id) watching.id = r.pipeline.id; if (['success', 'failed', 'canceled'].includes(r.pipeline?.status)) { await sleep(7000); return r; } await sleep(5000); }
    throw new Error(`no finished pipeline for ${what}`);
  };
  const hero = () => app().locator('.hero');

  await open('');
  if (process.env.DRY) { // only the clicks, on old data
    await S('show', 'web'); await open('pipelines/206'); await look(app().locator('.why'), 1.25); await sleep(1000); await page.screenshot({ path: '/out/dry0.png' });
    await click(app().locator('.why a')); await app().locator('.ln.err').first().waitFor({ timeout: 20000 }); console.log('ok log opens');
    await open(''); await wait(2, () => sleep(5000)); await click(app().locator('a.item[href^="#/pipelines/"]').first()); await app().locator('.graph').waitFor({ timeout: 20000 }); console.log('ok row opens', frames.length);
    await desk('dev'); const r = await run('dev', 'curl'); console.log(r.code, r.out); await S('step', 2, 'Release'); await mark('dev', '"version"'); await S('cap', 'Authors cannot approve their own code. Another person reviews, then it merges to main.'); await S('tag', 'ok', 'RELEASED'); await sleep(900); await page.screenshot({ path: '/out/dry1.png' });
    await part(3, 'An attacker gets in', 'They have the registry password and can run commands on the cluster.'); await page.screenshot({ path: '/out/dry2.png' });
    await open(''); await S('show', 'web'); await S('step', 3, 'Detect'); await S('cap', 'The console: the app is still version 1.1.'); await S('ff', true); await sleep(1500); await page.screenshot({ path: '/out/dry3.png' });
    await open('pipelines'); await S('ff', false); await sleep(1500); await page.screenshot({ path: '/out/dry4.png' }); await browser.close(); return;
  }
  const PART = process.env.PART || 'build', RESULT = '/out/result.json';
  let iid, total, blockedIn, reported, probe, mr, pipes;
  const keep = (o) => fs.writeFileSync(RESULT, JSON.stringify({ ...(fs.existsSync(RESULT) ? JSON.parse(fs.readFileSync(RESULT)) : {}), ...o }));
  if (PART === 'build') {
  await S('card', '<h1>SecurePipe</h1><p>From a developer\'s push to a running release, and what happens when an attacker gets in</p><p>Team C1NE.10</p>');
  await roll(true);
  await sleep(7000);

  // ---- 1. a developer sends code with a vulnerable library
  await part(1, 'A developer pushes vulnerable code', 'An old library slips into the new version. Will the pipeline catch it?');
  await desk('dev'); await S('step', 1, 'Push');
  await say('The developer prepares version 1.1 and adds an old django release.', 2500);
  await run('dev', 'version'); await run('dev', 'library'); await run('dev', 'commit');
  await S('cap', 'Push to GitLab. A merge request is opened at the same time.');
  const push = await run('dev', 'push'); if (push.code !== 0) console.log(push.out.slice(-1500)); must(push.code === 0, 'developer push'); await sleep(3500);

  await S('show', 'web'); await S('step', 1, 'Checks');
  await S('cap', 'The console sees it at once: who pushed, which commit, which stage is running.');
  await hero().getByText('Release 1.1 with django').waitFor({ timeout: 60000 }); await sleep(6000);
  const bad = await wait(9, finished('mr'), settled); must(bad.pipeline.status === 'failed', `pipeline #${bad.pipeline.id} stopped`);
  await app().locator('.hero .why li').first().waitFor({ timeout: 60000 });
  await look(app().locator('.hero .why'), 1.25);
  await S('cap', 'Stopped at quality-gate. The reason is clear: 4 critical vulnerabilities in django 1.11.0.'); await S('tag', 'bad', 'BLOCKED'); await sleep(7500);
  await S('cap', 'Click to open the log of the failed job.');
  await click(app().locator('.hero .why a')); await app().locator('.ln.err').first().waitFor({ timeout: 20000 });
  await say('The log opens at the first error. Nothing was built or deployed.', 6500);

  // ---- 2. the fix, the review, the release
  await part(2, 'Fix, review and release', 'Clean code has to go all the way to production.');
  await desk('dev'); await S('step', 2, 'Fix');
  await say('The developer removes the vulnerable library and pushes again.', 1500);
  await run('dev', 'unlibrary'); await run('dev', 'fix'); const p2 = await run('dev', 'push2'); must(p2.code === 0, 'second push'); await sleep(2000);
  await open(''); await S('show', 'web'); await S('cap', 'The pipeline checks everything again.');
  await hero().getByText('Remove vulnerable django').waitFor({ timeout: 60000 }); await sleep(2500);
  const good = await wait(7, finished('mr'), settled); must(good.pipeline.status === 'success', `pipeline #${good.pipeline.id} passed`);
  await S('cap', 'This time every check passes.'); await S('tag', 'ok', 'PASSED'); await sleep(3000);
  await desk('rev'); await S('step', 2, 'Release');
  await say('Authors cannot approve their own code. Another person reviews, then it merges to main.', 1500);
  const mg = await run('rev', 'merge', good.iid); must(mg.code === 0, 'review and merge'); await sleep(3000);
  await open(''); await S('show', 'web'); await S('cap', 'On main, the pipeline builds the image, signs it, then deploys it.');
  await hero().getByText(/Merge branch/).waitFor({ timeout: 60000 }); await sleep(3000);
  const rel = await wait(14, finished('main', good.iid), settled); must(rel.pipeline.status === 'success', `release pipeline #${rel.pipeline.id}`);
  await S('cap', 'Every stage done: scan, gate, build, sign, deploy.'); await S('tag', 'ok', 'RELEASED'); await sleep(4500);
  await ask('forward');
  await desk('dev'); await S('cap', 'Ask the running application which version it is.');
  const curl = await run('dev', 'curl'); must(/"version":\s*"1.1"/.test(curl.out), 'version 1.1 is live'); await mark('dev', '"version"'); await say('Version 1.1 is live.', 4000);
  await open('images'); await S('show', 'web'); await app().locator('.tbl tr').nth(1).waitFor();
  await look(app().locator('.tbl tbody tr').first(), 1.25);
  await say('The running image has a signature, an SBOM and provenance.', 6000);

  // the audit trail of this release: Vault's audit log names the CI job that used the signing key
  const t0 = Date.parse(rel.pipeline.created_at), t1 = Date.parse(rel.pipeline.updated_at) + 60000;
  const signedIn = (a) => (a.vault?.uses || []).some((u) => u.what === 'signed' && Date.parse(u.time) >= t0 && Date.parse(u.time) <= t1);
  must(signedIn(await get(`${APP}/api/audit`)), `Vault audit log has the signature of pipeline #${rel.pipeline.id}`);
  await open('audit'); await S('show', 'web');
  const signRow = app().locator('.tbl tbody tr', { hasText: 'Signed' }).filter({ hasText: `#${rel.pipeline.id}` }).first();
  await signRow.waitFor({ timeout: 40000 }); await look(signRow, 1.25);
  await say(`Who signed it is on record: Vault's audit log shows the CI job of pipeline #${rel.pipeline.id}, with a 15-minute token.`, 7000);

  mr = good.iid; pipes = [bad.pipeline.id, good.pipeline.id, rel.pipeline.id]; keep({ mr, pipes });
  } else if (PART === 'attack') {
  await S('card', ''); await roll(true);
  // ---- 3. the attack
  await ask('watch');
  await part(3, 'An attacker gets in', 'They have the registry password and can run commands on the cluster.');
  await desk('atk'); await S('step', 3, 'Attack');
  await say('They push a fake image to the registry.', 2500);
  const img = await run('atk', 'image'); must(img.code === 0, 'first image push accepted');
  await say('The registry accepts it: the password is real. Next, they swap the app for that image.', 3500);
  const dep = await run('atk', 'deploy'); must(dep.code !== 0 && /no matching signatures/.test(dep.out), 'deployment denied');
  blockedIn = dep.seconds.toFixed(1);
  await mark('atk', 'verify-securepipe-images', 'no matching signatures');
  await S('cap', `The cluster refuses in ${blockedIn} s: the image has no project signature.`); await S('tag', 'bad', 'BLOCKED'); await sleep(7000);

  await open(''); await S('show', 'web'); await S('step', 3, 'Detect');
  await S('cap', 'The console: the app is still version 1.1. Denials are collected once a minute.'); await sleep(2000);
  const item = app().locator('a.item[href^="#/incidents/"]').first();
  await wait(4, () => item.waitFor({ timeout: 180000 }));
  iid = Number((await item.getAttribute('href')).split('/').pop());
  await look(item, 1.25); await say('The incident appears on its own: which image was blocked, and why.', 5500);
  await click(item); await app().locator('.timeline li').nth(2).waitFor();
  const inc = async () => (await get(`${APP}/api/state`)).incidents.find((i) => i.iid === iid);
  const i1 = await inc();
  await say(`Blocked, then reported after ${human(seconds(i1.blocked_at, i1.created_at))}. The rest is up to the on-call engineer.`, 6500);

  // ---- 4. the response, and the same attack again
  await part(4, 'Incident response', 'Remove the fake image, close the way in, then try the attack again.');
  await desk('ops'); await S('step', 4, 'Respond');
  await say('On-call deletes the fake image, rotates the registry password and closes the incident: one command.', 2500);
  const res = await run('ops', 'respond', iid); must(res.code === 0, 'response'); await sleep(4500);
  await app().locator('.ci-pill', { hasText: 'Resolved' }).waitFor({ timeout: 60000 }); await app().getByText('Action taken').waitFor({ timeout: 20000 }); await S('show', 'web');
  const i2 = await inc(); total = seconds(i2.blocked_at, i2.closed_at); reported = seconds(i2.blocked_at, i2.created_at);
  await S('cap', `From block to resolved: ${human(total)}. Who did what, and when, is recorded.`); await S('tag', 'ok', 'RESOLVED'); await sleep(6500);
  await desk('atk'); await S('step', 4, 'Retry');
  await say('The attacker tries exactly the same thing again.', 1500);
  const again = await run('atk', 'image'); must(again.code !== 0 && /unauthorized|denied/i.test(again.out), 'second image push refused');
  await mark('atk', again.out.match(/unauthorized|denied/i)[0]);
  await S('cap', 'The old password no longer works: refused at the door.'); await S('tag', 'bad', 'REFUSED'); await sleep(5000);
  probe = await ask('probe'); must(probe.fail === 0 && probe.ok > 40, `application answered ${probe.ok}/${probe.ok + probe.fail}`);

  keep({ iid, total, blockedIn, reported, probe });
  } else { // AWS and the end card
  ({ iid, total, blockedIn, reported, probe, mr, pipes } = JSON.parse(fs.readFileSync(RESULT)));
  await S('card', ''); await roll(true);
  // ---- 5. the same image and the same attack on AWS
  if (!process.env.NO_AWS) {
    await part(5, 'The same on AWS', 'The same signed image and the same rules, on Amazon ECS in Sydney.');
    await desk('ops'); await S('step', 5, 'Deploy');
    await S('cap', 'On-call sends version 1.1 to AWS. No rebuild: the same signed image.'); await sleep(1500);
    const t5 = Date.now() - 5000;
    const up = await wait(12, () => run('ops', 'awsdeploy')); must(up.code === 0 && /"version":\s*"1.1"/.test(up.out) && /ALLOW/.test(up.out), 'AWS runs 1.1');
    await mark('ops', 'ALLOW'); await S('cap', 'AWS checks the proofs before starting it. All present, so it runs.'); await S('tag', 'ok', 'ALLOWED'); await sleep(6500);
    await mark('ops', '"version"'); await S('cap', 'Version 1.1 answers from its AWS address.'); await S('tag', 'ok', 'RUNNING'); await sleep(4500);
    await desk('ops'); await S('step', 5, 'Fake image');
    await S('cap', 'Now try to deploy an image nobody signed.'); await sleep(1000);
    const bad5 = await wait(9, () => run('ops', 'awsfake')); must(bad5.code === 0 && /DENY/.test(bad5.out) && /never started/.test(bad5.out), 'AWS refuses the unsigned image');
    await mark('ops', 'DENY', 'never started'); await S('cap', 'AWS refuses too: the fake image never started.'); await S('tag', 'bad', 'BLOCKED'); await sleep(7000);
    await mark('ops', '"version"'); await S('cap', 'The app on AWS is still version 1.1.'); await S('tag', 'ok', 'STILL RUNNING'); await sleep(4000);
    // the console reads the same decisions back from AWS (the hook's log), read only
    const both = async () => {
      for (let i = 0; i < 40; i++) {
        const a = await get(`${APP}/api/aws?days=1`).catch(() => ({}));
        const recent = (a.decisions || []).filter((d) => Date.parse(d.time) >= t5);
        if (recent[0]?.decision === 'DENY' && recent.some((d) => d.decision === 'ALLOW')) return a;
        await sleep(8000);
      }
      throw new Error('the console did not show the ALLOW and the DENY of this take');
    };
    // wait on the overview, then open the page so that it loads the fresh answer
    await open(''); await S('show', 'web'); await wait(3, both); await open('aws');
    const rows = app().locator('.tbl tbody tr');
    await rows.nth(1).waitFor({ timeout: 70000 }); await look(rows.first(), 1.15);
    await S('cap', 'The console reads both decisions back from AWS: the signed image allowed, the fake one denied.'); await sleep(7000);
  }

  await S('mark'); await S('step', 0, ''); await S('cap', '');
  await S('card', `<h1>Vulnerable code cannot pass the gate.<br>Unsigned images cannot run.</h1><table><tr><td>Fake image blocked in</td><td>${blockedIn} s</td></tr><tr><td>On-call notified after</td><td>${human(reported)}</td></tr><tr><td>Resolved after</td><td>${human(total)}</td></tr><tr><td>App during the attack</td><td>answered ${probe.ok}/${probe.ok} requests</td></tr>${process.env.NO_AWS ? '' : '<tr><td>Fake image on AWS</td><td>blocked too</td></tr>'}</table>`);
  await sleep(8000);
  }
  await roll(false); const end = Date.now() / 1000;
  const happened = [...(await page.evaluate(() => window.S.ev)), ...(await get(`${HOST}/typed`)).map(([t, k]) => [t + 0.06, k])];
  await browser.close();
  // the runner can stall for seconds in the middle of a typed line (seen: about 3 s); cut that still time out
  const keys = happened.filter(([, k]) => k === 'key' || k === 'enter').sort((p, q) => p[0] - q[0]);
  keys.forEach(([t, k], i) => { const n = keys[i + 1]; if (k === 'key' && n && n[1] === 'key' && n[0] - t > 0.25 && !fast.some(([a, b]) => n[0] > a && t < b)) fast.push([t + 0.04, n[0], 0.04]); });
  fast.sort((p, q) => p[0] - q[0]);

  // a fast forward of L seconds plays in d: steady for most of it, then slowing over the last tenth of the
  // wait, so the moment it ends is seen at nearly normal speed; a cut stall plays in d, evenly
  const ease = (T, L, d) => {
    const E = Math.min(1.2, 0.4 * d), e = 0.1 * L, k = (d - E) / (L - e), q = Math.min(1, (k * e) / E);
    if (T <= L - e) return k * T;
    const u = (T - (L - e)) / e; return d - E + E * (q * u + (1 - q) * u * u);
  };
  const at = (t) => { let o = t; for (const [a, b, d, slow] of fast) { if (t > b) o -= b - a - d; else if (t > a) o -= (t - a) - (slow ? ease(t - a, b - a, d) : (t - a) * d / (b - a)); } return o; };
  for (const [, b, , slow] of fast) if (slow) happened.push([b, 'ffend']);   // sfx.py: the result sound
  const list = ['ffconcat version 1.0'];
  frames.forEach(([n, t], k) => { list.push(`file ${n}`, `duration ${Math.max(0.0005, at(k + 1 < frames.length ? frames[k + 1][1] : end) - at(t)).toFixed(4)}`); });
  list.push(`file ${frames[frames.length - 1][0]}`);
  fs.writeFileSync(`${OUT}/list.txt`, list.join('\n'));
  // the same moments in video seconds; typing filmed under the fast-forward sign stays silent
  const start = at(frames[0][1]), inFast = (t) => fast.some(([a, b]) => t > a && t < b);
  const events = happened.filter(([t, k]) => t >= frames[0][1] - 1 && t <= end && !(inFast(t) && (k === 'key' || k === 'enter'))).map(([t, k]) => [Math.max(0, +(at(t) - start).toFixed(3)), k]).sort((a, b) => a[0] - b[0]);
  fs.writeFileSync(`/out/events-${PART}.json`, JSON.stringify({ seconds: +(at(end) - start).toFixed(3), events }));
  console.log(JSON.stringify({ iid, mr, pipes, waits: fast.map(([a, b, d]) => [Math.round(b - a), d]), frames: frames.length, blockedIn, reported, resolved: total, probe }));
})().catch((e) => { console.error('FAILED', e.message); process.exit(1); });
