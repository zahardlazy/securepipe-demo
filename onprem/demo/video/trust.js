// trust.js - the lab CA in Chromium's certificate store (NSS) of this container, so GitLab opens over
// verified HTTPS. The CA is mounted at /ca.pem; HOME must be writable.
const { execFileSync } = require('child_process');
const fs = require('fs');
module.exports = () => {
  const db = `${process.env.HOME}/.pki/nssdb`;
  fs.mkdirSync(db, { recursive: true });
  if (!fs.existsSync(`${db}/cert9.db`)) execFileSync('certutil', ['-d', `sql:${db}`, '-N', '--empty-password']);
  execFileSync('certutil', ['-d', `sql:${db}`, '-A', '-t', 'C,,', '-n', 'lab-root-ca', '-i', '/ca.pem']);
};
