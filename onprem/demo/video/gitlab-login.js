// gitlab-login.js - a browser window on the desktop (WSLg) where a person signs in to GitLab once, as the
// reviewer; the session is saved to /state/gitlab-reviewer1.json for the recording. Nobody types for them.
const { chromium } = require('playwright');
require('/w/trust.js')();
(async () => {
  const browser = await chromium.launch({ headless: false, args: ['--window-size=1100,800'] });
  const ctx = await browser.newContext({ viewport: null });
  const page = await ctx.newPage();
  await page.goto('https://gitlab.lab.local/users/sign_in');
  console.log('sign in as reviewer1 in the window that opened (the window waits until you sign in)');
  await page.waitForURL((u) => !u.pathname.startsWith('/users/'), { timeout: 0 });
  const me = await page.evaluate(() => fetch('/api/v4/user').then((r) => r.json()));
  if (me.username !== 'reviewer1') { console.log(`signed in as ${me.username}, not reviewer1`); process.exit(1); }
  await ctx.storageState({ path: '/state/gitlab-reviewer1.json' });
  console.log('saved: session of reviewer1');
  await browser.close();
})().catch((e) => { console.error(e.message); process.exit(1); });
