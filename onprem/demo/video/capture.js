// Step 1 of the demo video: do everything for real on the lab and write down what happened. Nothing is filmed
// here. Terminals: the real output of each command with its own clock (runner.py runs the commands). Console:
// real screenshots of the web page. The result is a list of directions, take-P/take.json, that film.js draws.
// Runs in the recorder container: PART=build|attack|aws node capture.js   (/out: onprem/tmp/video)
const { chromium } = require('playwright');
require('/w/trust.js')();
const fs = require('fs');

const HOST = 'http://127.0.0.1:18097', APP = 'http://127.0.0.1:18095';
const PART = process.env.PART || 'build', DIR = `/out/take-${PART}`, RESULT = '/out/result.json';
const GL = 'https://gitlab.lab.local', MR = `${GL}/securepipe/securepipe-demo/-/merge_requests`, ISSUES = `${GL}/securepipe/securepipe-demo/-/issues`;
const get = async (u) => { const r = await fetch(u); if (!r.ok) throw new Error(`${u}: ${r.status}`); return r.json(); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const now = () => Date.now() / 1000;
const seconds = (a, b) => Math.round((new Date(b) - new Date(a)) / 1000);
const human = (s) => (s < 60 ? `${s} giây` : `${Math.floor(s / 60)} phút ${s % 60} giây`);

const TEXT = {
  1: ['Push', 'dev1 gửi bản 1.1 từ laptop trong VLAN 10.'],
  2: ['Sửa, review, release', 'Merge request qua review, rồi chạy pipeline trên main.'],
  3: ['Máy 2 bị chiếm', 'Có root trên một worker production, kèm secret registry của CI và kubeconfig.'],
  4: ['Xử lý sự cố', 'On-call xóa image và đổi secret registry.'],
  5: ['AWS', 'Cùng image đã ký chạy trên Amazon ECS ở Sydney, qua cùng một bước kiểm tra.'],
};

(async () => {
  fs.rmSync(DIR, { recursive: true, force: true }); fs.mkdirSync(DIR, { recursive: true });
  const browser = await chromium.launch();
  // 1280x632 is the console's place on the stage (1920x948); 2.25 device pixels keep a zoom sharp
  const look_ = { viewport: { width: 1280, height: 632 }, deviceScaleFactor: 2.25, timezoneId: 'Asia/Ho_Chi_Minh', locale: 'en-GB', colorScheme: 'dark' };
  const page = await browser.newPage(look_);
  // GitLab, signed in as reviewer1 (login.sh), on the same place of the stage
  const gl = await (await browser.newContext({ ...look_, storageState: '/state/gitlab-reviewer1.json' })).newPage();
  let cur = page;
  const steps = [];
  const add = (t, o = {}) => steps.push({ t, ...o });
  let shots = 0, last = null, lastName = null;
  const shoot = async () => {
    const jpg = await cur.screenshot({ type: 'jpeg', quality: 92 });
    if (!last || !jpg.equals(last)) { lastName = `${String(shots++).padStart(5, '0')}.jpg`; fs.writeFileSync(`${DIR}/${lastName}`, jpg); last = jpg; }
    return lastName;
  };
  const shot = async () => add('shot', { f: await shoot() });
  // the console on screen: load a page of it and show it
  const open = async (hash, ready) => {
    add('unzoom'); cur = page;
    if (!page.url().startsWith(APP)) await page.goto(`${APP}/#/${hash}`);
    else await page.evaluate((h) => { location.hash = h; }, `#/${hash}`);
    await sleep(2500); if (ready) await page.locator(ready).first().waitFor({ timeout: 60000 }); await shot();
  };
  const web = () => add('show', { id: 'web' });
  // a GitLab page on screen, ready when `ready` is visible
  const openGL = async (url, ready) => {
    add('unzoom'); cur = gl; await gl.goto(url); await ready.first().waitFor({ timeout: 60000 }); await sleep(1500); await shot(); web();
  };
  // a real wait on another page (GitLab): pictures until `until` is true
  const watchOn = async (pg, until, timeout) => { const keep = cur; cur = pg; await watch(until, timeout); cur = keep; };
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
    add('card', { card: { kind: 'intro', title: 'SecurePipe', text: 'Từ một lần push tới bản release đang chạy, và một máy production bị chiếm', team: 'NHÓM C1NE.10' }, s: 7 });

    // ---- 1. dev1, in VLAN 10, sends release 1.1 with a vulnerable dependency
    part(1); desk('dev'); step(1, 'Máy dev');
    cap('Laptop của dev1 nằm trong VLAN 10. pfSense chỉ cho nó vào GitLab.'); hold(1);
    const net = await run('dev', 'nc');
    must(/gitlab\.lab\.local[^\n]*succeeded/.test(net.out) && /vault\.lab\.local[^\n]*timed out/.test(net.out)
      && /harbor\.lab\.local[^\n]*timed out/.test(net.out) && /192\.168\.20\.100[^\n]*timed out/.test(net.out), 'VLAN 10 reaches GitLab only');
    mark('dev', 'succeeded'); tag('ok', 'CHỈ GITLAB'); hold(2.4);
    step(1, 'Push');
    await ask('edit', 'release');
    cap('Bản 1.1: đổi version và thêm một thư viện mới.'); hold(0.8);
    await run('dev', 'diff'); mark('dev', 'django==1.11.0'); hold(2.2);
    await run('dev', 'commit');
    cap('Push lên GitLab, kèm merge request.');
    const push = await run('dev', 'push'); if (push.code !== 0) console.log(push.out.slice(-1500)); must(push.code === 0, 'developer push'); hold(2);

    await open(''); await hero().getByText('Release 1.1 with django').waitFor({ timeout: 90000 }); await shot(); web(); step(1, 'Kiểm tra');
    say('Console thấy ngay: ai push, commit nào, đang chạy stage nào.');
    const bad = await pipeline('mr'); must(bad.pipeline.status === 'failed', `pipeline #${bad.pipeline.id} stopped`);
    cap('Dừng ở quality-gate: django 1.11.0 có 4 lỗ hổng critical.'); tag('bad', 'BỊ CHẶN');
    await look(page.locator('.hero .why'), 1.25); hold(2.4);
    cap('Mở log của job bị lỗi.'); hold(0.8);
    await click(page.locator('.hero .why a')); await page.locator('.ln.err').first().waitFor({ timeout: 30000 }); await sleep(800); await shot();
    // the red lines are small on the whole page: zoom onto them so they can be read
    const errs = page.locator('.ln.err'), eb = [];
    for (let k = 0; k < Math.min(5, await errs.count()); k++) eb.push(await box(errs.nth(k)));
    const ex = Math.min(...eb.map((b) => b[0])), ey = Math.min(...eb.map((b) => b[1]));
    add('look', { box: [ex, ey, Math.max(...eb.map((b) => b[0] + b[2])) - ex, Math.max(...eb.map((b) => b[1] + b[3])) - ey], k: 1.6 });
    say('Log mở ngay dòng lỗi đầu tiên. Chưa có gì được build hay deploy.');

    // ---- 2. the fix, the review in GitLab, the release
    part(2); desk('dev'); step(2, 'Sửa');
    await ask('edit', 'fix');
    cap('dev1 bỏ thư viện django.'); hold(0.8);
    await run('dev', 'diff'); hold(1.2);
    await run('dev', 'fix'); const p2 = await run('dev', 'push2'); must(p2.code === 0, 'second push'); hold(1.5);
    await open(''); await hero().getByText('Remove vulnerable django').waitFor({ timeout: 90000 }); await shot(); web();
    say('Pipeline kiểm tra lại từ đầu.', 1.8);
    const good = await pipeline('mr'); must(good.pipeline.status === 'success', `pipeline #${good.pipeline.id} passed`);
    cap('Qua hết các bước kiểm tra.'); tag('ok', 'ĐẠT'); hold(2.2);
    step(2, 'Review');
    cap('Người viết code không tự approve được. reviewer1 review trên GitLab.');
    const approve = gl.getByRole('button', { name: 'Approve', exact: true });
    await openGL(`${MR}/${good.iid}`, approve); await look(approve, 1.3); hold(1);
    await click(approve); await gl.getByText(/Approved by/).first().waitFor({ timeout: 30000 }); await sleep(1500); await shot();
    const merge = gl.getByRole('button', { name: /^Merge$/ });
    await watchOn(gl, () => merge.isEnabled(), 120); await click(merge);
    // GitLab's own answer, then the page as it is now
    let merged = false;
    for (let n = 0; n < 45 && !merged; n++) { merged = (await ask('main', good.iid)).state === 'merged'; if (!merged) await sleep(2000); }
    must(merged, `MR !${good.iid} merged by reviewer1`);
    await gl.reload(); await gl.getByText(/Merged by/).first().waitFor({ timeout: 60000 }); await sleep(1500); await shot();
    say('Đã approve và merge vào main.', 1.8);
    await open(''); await hero().getByText(/Merge branch/).waitFor({ timeout: 90000 }); await shot(); web(); step(2, 'Release');
    say('Trên main, pipeline build image, ký rồi deploy.');
    const rel = await pipeline('main', good.iid); must(rel.pipeline.status === 'success', `release pipeline #${rel.pipeline.id}`);
    // the console reads the cluster on its own clock: wait (filmed) until Live shows the new pod serving the new digest
    await watch(async () => (await page.locator('.hero .stage-live .ci').getAttribute('aria-label')) === 'Healthy', 180);
    cap('Xong hết các stage: scan, gate, build, sign, deploy.'); tag('ok', 'ĐÃ RELEASE'); hold(2.4);
    await ask('forward');
    desk('dev'); cap('Gọi app từ laptop.');
    const curl = await run('dev', 'curl'); must(/"version":\s*"1.1"/.test(curl.out), 'version 1.1 is live'); mark('dev', '"version"'); say('Bản 1.1 đang chạy.');
    await open('images', '.tbl tr:nth-child(1)'); web();
    await look(page.locator('.tbl tbody tr').first(), 1.25);
    say('Image đang chạy có chữ ký, SBOM và provenance.');

    // the audit trail of this release: Vault's audit log names the CI job that used the signing key
    const t0 = Date.parse(rel.pipeline.created_at), t1 = Date.parse(rel.pipeline.updated_at) + 60000;
    const signedIn = (a) => (a.vault?.uses || []).some((u) => u.what === 'signed' && Date.parse(u.time) >= t0 && Date.parse(u.time) <= t1);
    must(signedIn(await get(`${APP}/api/audit`)), `Vault audit log has the signature of pipeline #${rel.pipeline.id}`);
    await open('audit');
    const signRow = page.locator('.tbl tbody tr', { hasText: 'Signed' }).filter({ hasText: `#${rel.pipeline.id}` }).first();
    await signRow.waitFor({ timeout: 40000 }); await shot(); web();
    await look(signRow, 1.25);
    say(`Audit log của Vault ghi lại ai ký: job CI của pipeline #${rel.pipeline.id}, dùng token 15 phút.`);
    hold(1.6);
    keep({ mr: good.iid, pipes: [bad.pipeline.id, good.pipeline.id, rel.pipeline.id] });
  } else if (PART === 'attack') {
    // ---- 3. machine 2 is compromised
    await ask('watch');
    part(3);
    await open('services/k3s', '.tbl');
    const m2 = page.locator('.tbl tbody tr', { hasText: 'sp-node-m2' }).first();
    must(/Ready/.test(await m2.innerText()), 'sp-node-m2 Ready');
    web(); step(3, 'Máy 2'); await look(m2, 1.3);
    say('sp-node-m2 là máy 2, worker production trong VLAN 200, nối vào cluster qua WireGuard.'); hold(1.2);
    desk('atk'); step(3, 'Tấn công');
    cap('Có shell root trên máy này, kèm secret registry của CI và kubeconfig admin.'); hold(1.5);
    const img = await run('atk', 'image'); must(img.code === 0, 'first image push accepted');
    say('Harbor nhận image vì secret còn đúng. Sau đó deployment được đổi sang image này.');
    const dep = await run('atk', 'deploy'); must(dep.code !== 0 && /no matching signatures/.test(dep.out), 'deployment denied');
    const blockedIn = dep.seconds.toFixed(1);
    mark('atk', 'verify-securepipe-images', 'no matching signatures'); tag('bad', 'BỊ CHẶN');
    say(`Kyverno từ chối sau ${blockedIn.replace('.', ',')} giây: image không có chữ ký của pipeline.`); hold(2.4);

    await open(''); web(); step(3, 'Phát hiện');
    say('App vẫn chạy bản 1.1. Các lần bị từ chối được gom mỗi phút một lần.', 1.8);
    const item = page.locator('a.item[href^="#/incidents/"]').first();
    await watch(() => item.isVisible(), 300);
    const iid = Number((await item.getAttribute('href')).split('/').pop());
    await look(item, 1.25); say('Incident tự mở: image nào bị chặn và vì sao.');
    await click(item); await page.locator('.timeline li').nth(2).waitFor(); await sleep(800); await shot();
    await look(page.locator('.timeline'), 1.3);
    const inc = async () => (await get(`${APP}/api/state`)).incidents.find((i) => i.iid === iid);
    const i1 = await inc();
    say(`Bị chặn, rồi báo on-call sau ${human(seconds(i1.blocked_at, i1.created_at))}.`); hold(1.6);

    // ---- 4. on-call: remove the image, renew the secrets, close the incident; the same push again
    part(4); desk('ops'); step(4, 'Xóa image');
    cap('On-call xóa image trên Harbor.'); hold(1);
    const del = await run('ops', 'delete'); must(/HTTP 200/.test(del.out), 'image deleted'); mark('ops', 'HTTP 200'); hold(1.6);
    step(4, 'Đổi secret');
    cap('Đổi cả hai secret registry của CI, secret bị lộ hết dùng được.'); hold(1);
    const rot = await run('ops', 'rotate'); must(rot.code === 0 && /ci-blue/.test(rot.out) && /ci-green/.test(rot.out), 'both robots renewed'); mark('ops', 'ci-blue', 'ci-green'); hold(2);
    step(4, 'Đóng sự cố');
    cap('Ghi lại việc đã làm và đóng incident trên GitLab.');
    await openGL(`${ISSUES}/${iid}`, gl.getByRole('button', { name: 'Close issue' }));
    await gl.locator('[contenteditable="true"]').last().click();
    await gl.keyboard.type('Đã xóa app-hotfix trên Harbor. Đã đổi cả hai secret registry của CI (ci-blue, ci-green), secret bị lộ không dùng được nữa.', { delay: 8 });
    await sleep(600); await shot(); hold(1.4);
    const close = gl.getByRole('button', { name: /Comment and close/ });
    await click(close); await gl.getByText(/^Closed$/).first().waitFor({ timeout: 30000 }); await sleep(1500); await shot(); hold(1.2);
    await open(`incidents/${iid}`); await page.locator('.ci-pill', { hasText: 'Resolved' }).waitFor({ timeout: 90000 });
    await page.getByText('Action taken').waitFor({ timeout: 20000 }); await sleep(800); await shot(); web();
    await look(page.locator('.timeline'), 1.3);
    const i2 = await inc(), total = seconds(i2.blocked_at, i2.closed_at), reported = seconds(i2.blocked_at, i2.created_at);
    tag('ok', 'ĐÃ XỬ LÝ'); say(`Từ lúc chặn tới lúc xử lý xong: ${human(total)}. Ai làm gì, lúc nào đều được ghi lại.`); hold(2.4);
    desk('atk'); step(4, 'Thử lại');
    cap('Push lại y như cũ từ máy 2.'); hold(1.2);
    const again = await run('atk', 'image'); must(again.code !== 0 && /unauthorized|denied|authentication required/i.test(again.out), 'second image push refused');
    mark('atk', again.out.match(/unauthorized|denied|authentication required/i)[0]); tag('bad', 'BỊ TỪ CHỐI');
    say('Secret bị lộ không dùng được nữa.'); hold(2.2);
    const probe = await ask('probe'); must(probe.fail === 0 && probe.ok > 40, `application answered ${probe.ok}/${probe.ok + probe.fail}`);
    keep({ iid, total, blockedIn, reported, probe });
  } else { // AWS and the end card
    const { total, blockedIn, reported, probe } = JSON.parse(fs.readFileSync(RESULT));
    if (!process.env.NO_AWS) {
      part(5); desk('ops'); step(5, 'Release');
      cap('On-call lấy digest của bản 1.1 đang chạy ở lab.'); hold(1);
      const t5 = Date.now() - 5000;
      const dg = await run('ops', 'digest'); must(/^sha256:[0-9a-f]{64}$/m.test(dg.out), 'digest of the on-prem release');
      cap('Image này đã ở ECR. cosign kiểm chữ ký, SBOM, provenance và kết quả scan ngay trên ECR.');
      const vf = await run('ops', 'verify');
      must(['cosign/sign/v1', 'cyclonedx.org/bom', 'slsa.dev/provenance', 'vuln-summary'].every((x) => vf.out.includes(x)), 'signature, SBOM, provenance and scan verify on ECR');
      mark('ops', 'https://sigstore.dev/cosign/sign/v1', 'vuln-summary/v1');
      cap('Task definition mới dùng đúng digest đó, rồi cập nhật ECS service.');
      const rl = await run('ops', 'release'); must(rl.code === 0 && /revision \d+/.test(rl.out), 'release task definition');
      const u1 = await run('ops', 'update'); must(u1.code === 0, 'service updated to the release');
      cap('ECS hỏi admission hook trước khi chạy.');
      const al = await run('ops', 'allow'); must(/ALLOW/.test(al.out), 'AWS admits the signed release');
      mark('ops', 'ALLOW'); tag('ok', 'CHO PHÉP'); say('Hook kiểm chữ ký, SBOM, provenance và kết quả scan: ALLOW.'); hold(1.6);
      const c1 = await run('ops', 'albcurl'); must(/"version":\s*"1.1"/.test(c1.out), 'AWS runs 1.1');
      mark('ops', '"version"'); tag('ok', 'ĐANG CHẠY'); say('App trên AWS trả về bản 1.1.'); hold(1.4);
      desk('atk'); step(5, 'Image chưa ký');
      cap('Dùng AWS key của tài khoản, push lên ECR một image build ngoài pipeline.'); hold(1.2);
      const ep = await run('atk', 'ecrpush'); must(ep.code === 0 && /digest: sha256:/.test(ep.out), 'ECR push');
      const ed = await run('atk', 'ecrdigest'); must(/sha256:/.test(ed.out), 'ECR digest');
      cap('Trỏ ECS service sang image đó.'); hold(1);
      const td = await run('atk', 'taskdef'); must(td.code === 0, 'task definition registered');
      const us = await run('atk', 'update'); must(us.code === 0, 'service updated');
      cap('ECS vẫn hỏi admission hook trước.');
      const st = await run('atk', 'stable'); must(/DENY/.test(st.out), 'AWS refuses the unsigned image');
      mark('atk', 'DENY'); tag('bad', 'BỊ CHẶN'); say('DENY: không có chữ ký hợp lệ. Image không được chạy.'); hold(2);
      const ac = await run('atk', 'albcurl'); must(/"version":\s*"1.1"/.test(ac.out), 'AWS still runs 1.1');
      mark('atk', '"version"'); tag('ok', 'VẪN CHẠY'); say('Bản 1.1 vẫn chạy.'); hold(1.4);
      // the console reads the same decisions back from AWS (the hook's log), read only
      await open(''); cap('Console đọc lại hai quyết định này từ AWS.'); web();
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
      say('Image đã ký được cho chạy, image chưa ký bị từ chối.'); hold(2.4);
    }
    add('unmark'); step(0, ''); cap('');
    const sec = (s) => (s < 60 ? { n: s, unit: 'giây' } : { v: `${Math.floor(s / 60)}<small>phút</small> ${s % 60}<small>giây</small>` });
    const stats = [{ n: Number(blockedIn), dec: 1, unit: 'giây', k: 'Chặn image giả sau' }, { ...sec(reported), k: 'Báo on-call sau' },
      { ...sec(total), k: 'Từ lúc chặn tới lúc xử lý xong' }, { n: probe.ok, unit: `/${probe.ok}`, k: 'App trả lời trong lúc bị tấn công' }];
    if (!process.env.NO_AWS) stats.push({ v: 'Bị chặn', k: 'Image chưa ký trên AWS' });
    add('card', { card: { kind: 'end', stats }, s: 8 });
  }
  await browser.close();
  fs.writeFileSync(`${DIR}/take.json`, JSON.stringify(steps));
  console.log(JSON.stringify({ take: PART, steps: steps.length, shots }));
})().catch((e) => { console.error('FAILED', e.message); process.exit(1); });
