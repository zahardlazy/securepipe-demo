// Step 1 of the demo video: do everything for real on the lab and write down what happened. Nothing is filmed
// here. Terminals: the real output of each command with its own clock (runner.py runs the commands). Console:
// real screenshots of the web page. The result is a list of directions, take-P/take.json, that film.js draws.
// Runs in the recorder container: PART=build|attack|aws node capture.js   (/out: onprem/tmp/video)
const { chromium } = require('playwright');
const fs = require('fs');

const HOST = 'http://127.0.0.1:18097', APP = 'http://127.0.0.1:18095';
const PART = process.env.PART || 'build', DIR = `/out/take-${PART}`, RESULT = '/out/result.json';
const get = async (u) => { const r = await fetch(u); if (!r.ok) throw new Error(`${u}: ${r.status}`); return r.json(); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const now = () => Date.now() / 1000;
const seconds = (a, b) => Math.round((new Date(b) - new Date(a)) / 1000);
const human = (s) => (s < 60 ? `${s} s` : `${Math.floor(s / 60)} min ${s % 60} s`);

const TEXT = {
  1: ['A developer pushes vulnerable code', 'An old library slips into the new version. Will the pipeline catch it?'],
  2: ['Fix, review and release', 'Clean code has to go all the way to production.'],
  3: ['An attacker gets in', 'They have the registry password and can run commands on the cluster.'],
  4: ['Incident response', 'Remove the fake image, close the way in, then try the attack again.'],
  5: ['The same on AWS', 'The same signed image and the same rules, on Amazon ECS in Sydney.'],
};

(async () => {
  fs.rmSync(DIR, { recursive: true, force: true }); fs.mkdirSync(DIR, { recursive: true });
  const browser = await chromium.launch();
  // 1280x632 is the console's place on the stage (1920x948); 2.25 device pixels keep a zoom sharp
  const page = await browser.newPage({ viewport: { width: 1280, height: 632 }, deviceScaleFactor: 2.25, timezoneId: 'Asia/Ho_Chi_Minh', locale: 'en-GB', colorScheme: 'dark' });
  const steps = [];
  const add = (t, o = {}) => steps.push({ t, ...o });
  let shots = 0, last = null, lastName = null;
  const shoot = async () => {
    const jpg = await page.screenshot({ type: 'jpeg', quality: 92 });
    if (!last || !jpg.equals(last)) { lastName = `${String(shots++).padStart(5, '0')}.jpg`; fs.writeFileSync(`${DIR}/${lastName}`, jpg); last = jpg; }
    return lastName;
  };
  const shot = async () => add('shot', { f: await shoot() });
  // the console on screen: load a page of it and show it
  const open = async (hash, ready) => {
    add('unzoom');
    if (!page.url().startsWith(APP)) await page.goto(`${APP}/#/${hash}`);
    else await page.evaluate((h) => { location.hash = h; }, `#/${hash}`);
    await sleep(2500); if (ready) await page.locator(ready).first().waitFor({ timeout: 60000 }); await shot();
  };
  const web = () => add('show', { id: 'web' });
  const box = async (loc) => { await loc.waitFor({ timeout: 60000 }); await loc.scrollIntoViewIfNeeded(); await sleep(200); await shot(); const b = await loc.boundingBox(); return [b.x, b.y, b.width, b.height].map((v) => v * 1.5); };
  const look = async (loc, k = 1.3) => add('look', { box: await box(loc), k });
  const click = async (loc) => {
    add('unzoom'); const [x, y, w, h] = await box(loc);
    add('click', { x: x + w / 2, y: y + h / 2 }); await loc.click(); await sleep(1500);
  };
  const cap = (text) => add('cap', { text });
  const tag = (kind, text) => add('tag', { kind, text });
  const hold = (s) => add('hold', { s });
  const say = (text, s = 2.4) => { cap(text); hold(s); };
  const step = (n, name) => add('step', { n, name });
  const run = async (who, name, arg) => {
    const r = await get(`${HOST}/run/${who}/${name}${arg ? `/${arg}` : ''}`);
    add('term', { who, cmd: r.cmd, chunks: r.chunks, seconds: r.seconds }); return r;
  };
  const desk = (who) => { add('unmark'); add('clear', { who }); add('show', { id: who }); };
  const part = (n) => { step(n, ''); cap(''); add('card', { card: { kind: 'part', n, title: TEXT[n][0], text: TEXT[n][1] }, s: 5 }); };
  const mark = (who, a, b) => add('mark', { who, a, b });
  const ask = (name, arg) => get(`${HOST}/ask/${name}${arg ? `/${arg}` : ''}`);
  const must = (ok, what) => { if (!ok) throw new Error(`not as expected: ${what}`); console.log('ok', what); };
  // a real wait on the console: a screenshot twice a second until `until` says the result is on the page.
  // film.js plays these faster; the last picture is the one with the result.
  const watch = async (until, timeout = 1800) => {
    const a = now(), list = [];
    const check = () => until().catch((e) => { if (e.fatal) throw e; return false; });
    for (;;) {
      // asked before and after the screenshot: a result that landed in between is photographed again, so the
      // last picture is the first one that shows it
      const before = await check(), at = +(now() - a).toFixed(2);
      let f = await shoot();
      const after = await check();
      if (after && !before) f = await shoot();
      list.push([at, f]);
      if (before || after) break;
      if (now() - a > timeout) throw new Error('the console never showed the result');
      await sleep(400);
    }
    add('wait', { shots: list, seconds: now() - a });
  };
  const hero = () => page.locator('.hero');
  // wait until the console's latest pipeline is the one asked for and shows Passed or Failed
  const pipeline = async (what, arg) => {
    let found = null, asked = 0;
    await watch(async () => {
      if (now() - asked > 4) { asked = now(); const r = await ask(what, arg).catch(() => null); if (r?.pipeline?.id) found = r; }
      if (!found) return false;
      const t = (await hero().innerText()).trim();
      return t.includes(`#${found.pipeline.id}`) && /^(Passed|Failed)\b/.test(t);
    });
    found = await ask(what, arg);
    return found;
  };
  const keep = (o) => fs.writeFileSync(RESULT, JSON.stringify({ ...(fs.existsSync(RESULT) ? JSON.parse(fs.readFileSync(RESULT)) : {}), ...o }));

  if (PART === 'build') {
    add('card', { card: { kind: 'intro', title: 'SecurePipe', text: 'From a developer\'s push to a running release, and what happens when an attacker gets in', team: 'TEAM C1NE.10' }, s: 7 });

    // ---- 1. a developer sends code with a vulnerable library
    part(1); desk('dev'); step(1, 'Push');
    cap('The developer prepares version 1.1 and adds an old django release.'); hold(1.5);
    await run('dev', 'version'); await run('dev', 'library'); await run('dev', 'commit');
    cap('Push to GitLab. A merge request is opened at the same time.');
    const push = await run('dev', 'push'); if (push.code !== 0) console.log(push.out.slice(-1500)); must(push.code === 0, 'developer push'); hold(2);

    await open(''); await hero().getByText('Release 1.1 with django').waitFor({ timeout: 90000 }); await shot(); web(); step(1, 'Checks');
    say('The console sees it at once: who pushed, which commit, which stage is running.');
    const bad = await pipeline('mr'); must(bad.pipeline.status === 'failed', `pipeline #${bad.pipeline.id} stopped`);
    cap('Stopped at quality-gate. The reason is clear: 4 critical vulnerabilities in django 1.11.0.'); tag('bad', 'BLOCKED');
    await look(page.locator('.hero .why'), 1.25); hold(2.4);
    cap('Click to open the log of the failed job.'); hold(1);
    await click(page.locator('.hero .why a')); await page.locator('.ln.err').first().waitFor({ timeout: 30000 }); await sleep(800); await shot();
    say('The log opens at the first error. Nothing was built or deployed.');

    // ---- 2. the fix, the review, the release
    part(2); desk('dev'); step(2, 'Fix');
    cap('The developer removes the vulnerable library and pushes again.'); hold(1.2);
    await run('dev', 'unlibrary'); await run('dev', 'fix'); const p2 = await run('dev', 'push2'); must(p2.code === 0, 'second push'); hold(1.5);
    await open(''); await hero().getByText('Remove vulnerable django').waitFor({ timeout: 90000 }); await shot(); web();
    say('The pipeline checks everything again.', 1.8);
    const good = await pipeline('mr'); must(good.pipeline.status === 'success', `pipeline #${good.pipeline.id} passed`);
    cap('This time every check passes.'); tag('ok', 'PASSED'); hold(2.2);
    desk('rev'); step(2, 'Release');
    cap('Authors cannot approve their own code. Another person reviews, then it merges to main.'); hold(1.8);
    const mg = await run('rev', 'merge', good.iid); must(mg.code === 0, 'review and merge'); hold(1.8);
    await open(''); await hero().getByText(/Merge branch/).waitFor({ timeout: 90000 }); await shot(); web();
    say('On main, the pipeline builds the image, signs it, then deploys it.');
    const rel = await pipeline('main', good.iid); must(rel.pipeline.status === 'success', `release pipeline #${rel.pipeline.id}`);
    cap('Every stage done: scan, gate, build, sign, deploy.'); tag('ok', 'RELEASED'); hold(2.4);
    await ask('forward');
    desk('dev'); cap('Ask the running application which version it is.');
    const curl = await run('dev', 'curl'); must(/"version":\s*"1.1"/.test(curl.out), 'version 1.1 is live'); mark('dev', '"version"'); say('Version 1.1 is live.');
    await open('images', '.tbl tr:nth-child(1)'); web();
    await look(page.locator('.tbl tbody tr').first(), 1.25);
    say('The running image has a signature, an SBOM and provenance.');

    // the audit trail of this release: Vault's audit log names the CI job that used the signing key
    const t0 = Date.parse(rel.pipeline.created_at), t1 = Date.parse(rel.pipeline.updated_at) + 60000;
    const signedIn = (a) => (a.vault?.uses || []).some((u) => u.what === 'signed' && Date.parse(u.time) >= t0 && Date.parse(u.time) <= t1);
    must(signedIn(await get(`${APP}/api/audit`)), `Vault audit log has the signature of pipeline #${rel.pipeline.id}`);
    await open('audit');
    const signRow = page.locator('.tbl tbody tr', { hasText: 'Signed' }).filter({ hasText: `#${rel.pipeline.id}` }).first();
    await signRow.waitFor({ timeout: 40000 }); await shot(); web();
    await look(signRow, 1.25);
    say(`Who signed it is on record: Vault's audit log shows the CI job of pipeline #${rel.pipeline.id}, with a 15-minute token.`);
    hold(1.6);
    keep({ mr: good.iid, pipes: [bad.pipeline.id, good.pipeline.id, rel.pipeline.id] });
  } else if (PART === 'attack') {
    // ---- 3. the attack
    await ask('watch');
    part(3); desk('atk'); step(3, 'Attack');
    cap('They push a fake image to the registry.'); hold(1.5);
    const img = await run('atk', 'image'); must(img.code === 0, 'first image push accepted');
    say('The registry accepts it: the password is real. Next, they swap the app for that image.');
    const dep = await run('atk', 'deploy'); must(dep.code !== 0 && /no matching signatures/.test(dep.out), 'deployment denied');
    const blockedIn = dep.seconds.toFixed(1);
    mark('atk', 'verify-securepipe-images', 'no matching signatures'); tag('bad', 'BLOCKED');
    say(`The cluster refuses in ${blockedIn} s: the image has no project signature.`); hold(2.4);

    await open(''); web(); step(3, 'Detect');
    say('The console: the app is still version 1.1. Denials are collected once a minute.', 1.8);
    const item = page.locator('a.item[href^="#/incidents/"]').first();
    await watch(() => item.isVisible(), 300);
    const iid = Number((await item.getAttribute('href')).split('/').pop());
    await look(item, 1.25); say('The incident appears on its own: which image was blocked, and why.');
    await click(item); await page.locator('.timeline li').nth(2).waitFor(); await sleep(800); await shot();
    const inc = async () => (await get(`${APP}/api/state`)).incidents.find((i) => i.iid === iid);
    const i1 = await inc();
    say(`Blocked, then reported after ${human(seconds(i1.blocked_at, i1.created_at))}. The rest is up to the on-call engineer.`); hold(1.6);

    // ---- 4. the response, and the same attack again
    part(4); desk('ops'); step(4, 'Respond');
    cap('On-call deletes the fake image, rotates the registry password and closes the incident: one command.'); hold(2);
    const res = await run('ops', 'respond', iid); must(res.code === 0, 'response'); hold(2.4);
    await page.locator('.ci-pill', { hasText: 'Resolved' }).waitFor({ timeout: 90000 }); await page.getByText('Action taken').waitFor({ timeout: 20000 }); await sleep(800); await shot(); web();
    const i2 = await inc(), total = seconds(i2.blocked_at, i2.closed_at), reported = seconds(i2.blocked_at, i2.created_at);
    tag('ok', 'RESOLVED'); say(`From block to resolved: ${human(total)}. Who did what, and when, is recorded.`); hold(2.4);
    desk('atk'); step(4, 'Retry');
    cap('The attacker tries exactly the same thing again.'); hold(1.2);
    const again = await run('atk', 'image'); must(again.code !== 0 && /unauthorized|denied/i.test(again.out), 'second image push refused');
    mark('atk', again.out.match(/unauthorized|denied/i)[0]); tag('bad', 'REFUSED');
    say('The old password no longer works: refused at the door.'); hold(2.2);
    const probe = await ask('probe'); must(probe.fail === 0 && probe.ok > 40, `application answered ${probe.ok}/${probe.ok + probe.fail}`);
    keep({ iid, total, blockedIn, reported, probe });
  } else { // AWS and the end card
    const { total, blockedIn, reported, probe } = JSON.parse(fs.readFileSync(RESULT));
    if (!process.env.NO_AWS) {
      part(5); desk('ops'); step(5, 'Deploy');
      cap('On-call sends version 1.1 to AWS. No rebuild: the same signed image.'); hold(1.5);
      const t5 = Date.now() - 5000;
      const up = await run('ops', 'awsdeploy'); must(up.code === 0 && /"version":\s*"1.1"/.test(up.out) && /ALLOW/.test(up.out), 'AWS runs 1.1');
      mark('ops', 'ALLOW'); tag('ok', 'ALLOWED'); say('AWS checks the proofs before starting it. All present, so it runs.'); hold(2.2);
      mark('ops', '"version"'); tag('ok', 'RUNNING'); say('Version 1.1 answers from its AWS address.'); hold(1.6);
      desk('ops'); step(5, 'Fake image');
      cap('Now try to deploy an image nobody signed.'); hold(1.2);
      const bad5 = await run('ops', 'awsfake'); must(bad5.code === 0 && /DENY/.test(bad5.out) && /never started/.test(bad5.out), 'AWS refuses the unsigned image');
      mark('ops', 'DENY', 'never started'); tag('bad', 'BLOCKED'); say('AWS refuses too: the fake image never started.'); hold(2.4);
      mark('ops', '"version"'); tag('ok', 'STILL RUNNING'); say('The app on AWS is still version 1.1.'); hold(1.4);
      // the console reads the same decisions back from AWS (the hook's log), read only
      await open(''); cap('The console shows the same two decisions, read from AWS.'); web();
      let asked = 0, seen = false;
      await watch(async () => {
        if (now() - asked > 7) {
          asked = now(); const a = await get(`${APP}/api/aws?days=1`).catch(() => ({}));
          const recent = (a.decisions || []).filter((d) => Date.parse(d.time) >= t5);
          seen = recent[0]?.decision === 'DENY' && recent.some((d) => d.decision === 'ALLOW');
        }
        return seen;
      }, 320);
      await open('aws', '.tbl tbody tr:nth-child(2)');
      await look(page.locator('.tbl tbody tr').first(), 1.15);
      say('The console reads both decisions back from AWS: the signed image allowed, the fake one denied.'); hold(2.4);
    }
    add('unmark'); step(0, ''); cap('');
    const sec = (s) => (s < 60 ? { n: s, unit: 's' } : { v: `${Math.floor(s / 60)}<small>min</small> ${s % 60}<small>s</small>` });
    const stats = [{ n: Number(blockedIn), dec: 1, unit: 's', k: 'Fake image blocked in' }, { ...sec(reported), k: 'On-call notified after' },
      { ...sec(total), k: 'From block to resolved' }, { n: probe.ok, unit: `/${probe.ok}`, k: 'App answered during the attack' }];
    if (!process.env.NO_AWS) stats.push({ v: 'Blocked', k: 'The fake image on AWS too' });
    add('card', { card: { kind: 'end', stats }, s: 8 });
  }
  await browser.close();
  fs.writeFileSync(`${DIR}/take.json`, JSON.stringify(steps));
  console.log(JSON.stringify({ take: PART, steps: steps.length, shots }));
})().catch((e) => { console.error('FAILED', e.message); process.exit(1); });
