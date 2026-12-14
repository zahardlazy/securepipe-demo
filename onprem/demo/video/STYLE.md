# The demo video: how it is made, and why

A silent product demo: no voice, no music. The screen tells the story; captions say what to notice; short
sounds mark each action. The same recipe works for any screen demo.

## Rules

1. **Everything on screen is real.** The terminals run real commands (`runner.py`); the console shows the
   real lab. Nothing is mocked, so every number in the video can be checked.
2. **One idea per shot, said in the caption.** The caption sits under the picture, never on top of it.
   Each caption answers "what should I notice here?" in one sentence.
3. **Show where to look.** Every zoom ends with a yellow frame around the one thing that matters; the
   rest of the page dims. Terminal lines that matter get the same frame. The cursor moves to a button
   before it clicks.
4. **A sound for each action, nothing else.** Sounds confirm what the eye sees. They are short and they
   never play over silence for their own sake: no music, no ambience.
5. **A result is a colour and a sound.** Green tag and a rising chime: passed, released, resolved.
   Red tag and a falling double tone: blocked, refused.
6. **Waiting is shown, not hidden.** Long waits are filmed and played faster under a "Fast forward" sign,
   so the viewer knows time was cut.
7. **Parts are announced, with the brand.** The video opens on the SecurePipe shield: it draws itself,
   fills red, the check mark appears, a light runs across it, then the six steps of the pipeline light up
   from Commit to Deploy. Each part opens on a card: a large number, the title, one sentence, and five bars
   that show how far we are. The end card counts up the measured results. Cards cross-fade in and out.
8. **Made to be watched anywhere.** The file has one chapter per part (players can jump) and a cover image.

## Sounds

`sfx.py` makes every sound in code, so there is no file to license. The stage and the runner log each
action with its time (`events-<take>.json`), so a sound lands exactly on its action.

| Action | Sound | Peak |
|---|---|---|
| typing in a terminal | a real recording of typing: each burst gets an unbroken stretch of it, as long as the text takes to appear, cut between two keystrokes; silent when the terminal is not on screen | about -10 dB |
| Enter | one of the loudest keystrokes of the same recording | -9 dB |
| mouse click | a real recording of a mouse click, press and release (`tmp/video/keysrc/click.wav`, not in git; without it: two sharp synthetic ticks) | -7 dB |
| zoom in / zoom out | rising / falling air | -10 / -14 dB |
| yellow frame or line mark appears | soft pop | -14 dB |
| new part card | sweep and a low hit | -5 dB |
| a terminal window opens / closes (pops up / away) | a quick rising pop / the same falling, softer | -13 / -15 dB |
| green tag / red tag | two notes up / two low tones down | -7.5 dB |
| fast forward starts | short tape whir | -17 dB |
| intro: the shield draws, fills, the check appears, the light runs | rising air, a low hit with a soft bell chord, a pop, a sparkle | up to -6 dB |
| intro: each pipeline step lights / end card: each result appears | a soft bell tick, one note higher each time | -16 dB |

Picture: nothing is screen-recorded. A take has two steps. `capture.js` does everything for real and notes it in
`take-<take>/`: each command's output with its own clock, and real screenshots of the console (twice a second while
waiting). `film.js` then draws every picture at 60 a second from those notes. Keystrokes, scrolls, zooms and fades
are computed per picture, so the load of the machine cannot make the video stutter. A wait longer than 3 s is played
faster, at most 5 s on screen, with a clock that counts the real seconds; it ends on the picture where the result
appears, and the tag and its sound are in that same picture. Captions are Vietnamese (slide terms such as pipeline,
image, digest, SBOM stay as they are) and stay on screen long enough to read while watching: 1.2 s plus 11 characters a
second, but a caption never holds the picture more than 5 s. What matters stands still for 5 s, never longer: a zoom
that lands on its frame, a framed terminal line, a result tag, a page opened by a click (the log). Holds that start
together overlap instead of adding up. Cards are
drawn over the screen change, so no old card text shows underneath. No popup on a terminal switch.

Typing and clicking must sound different (the key rings like a plastic case, the mouse is a dry high tick), or the viewer
cannot tell them apart. Peaks stay under -1 dBFS; the loudest things are the part cards and the results.
Typing filmed under the fast-forward sign stays silent.

## Make it

```bash
bash onprem/demo/video/record.sh build     # parts 1-2; the app must answer 1.0
bash onprem/demo/video/record.sh attack    # parts 3-4
bash onprem/scripts/aws-demo.sh wake && bash onprem/demo/video/record.sh aws; bash onprem/scripts/aws-demo.sh sleep
bash onprem/demo/video/record.sh join      # -> onprem/tmp/video/securepipe-demo.mp4
python3 onprem/demo/video/restore.py       # release 1.0 again
```

To change the look, the timing or a sound, edit `film.js`, `film.html`, `cards.html` or `sfx.py` and run
`record.sh film build` (and `attack`, `aws`), then `record.sh join`: the lab is not needed. To change what happens or a
caption, edit `capture.js` and record that take again.

`record.sh join` also writes the chapters (`chapters.js`) and `securepipe-demo-cover.png`.

## Lessons

- Never film a live browser: any stall of the machine is in the video, and filming slows what is filmed. Capture the
  facts, draw the video afterwards.
- Log events where they are decided; do not guess them from the picture.
- One sound per character from synthesis sounded like a machine gun: each burst of typing plays an unbroken stretch of
  a real recording (`onprem/tmp/video/keysrc/typing.wav`, 44.1 kHz, not in git; `click.wav` beside it).
- Dimming a dark page needs about 50% black to be seen.
- A two-line title that slides up inside a mask gets its second line cut mid-way: fade and lift it instead.
