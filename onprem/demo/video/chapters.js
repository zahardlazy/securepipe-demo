// Chapters of the joined video, one per title card (cards-<take>.json), as an ffmetadata file for ffmpeg.
const fs = require('fs');
const { execFileSync } = require('child_process');

const NAMES = { intro: 'SecurePipe', 1: '1 · Vulnerable push', 2: '2 · Fix and release', 3: '3 · Attack', 4: '4 · Response', 5: '5 · AWS', end: 'Summary' };
const marks = [];
let offset = 0;
for (const take of ['build', 'attack', 'aws']) {
  for (const c of JSON.parse(fs.readFileSync(`/out/cards-${take}.json`))) marks.push([offset + c.start, NAMES[c.n || c.kind]]);
  offset += Number(execFileSync('ffprobe', ['-v', 'error', '-show_entries', 'format=duration', '-of', 'csv=p=0', `/out/part-${take}.mp4`]).toString());
}
const ms = (s) => Math.round(s * 1000);
const out = [';FFMETADATA1', 'title=SecurePipe: a supply-chain demo, team C1NE.10'];
marks.forEach(([t, name], k) => out.push('[CHAPTER]', 'TIMEBASE=1/1000', `START=${ms(k ? t : 0)}`, `END=${ms(k + 1 < marks.length ? marks[k + 1][0] : offset)}`, `title=${name}`));
fs.writeFileSync('/out/chapters.txt', `${out.join('\n')}\n`);
console.log(marks.map(([t, n]) => `${t.toFixed(1)} ${n}`).join(' | '));
