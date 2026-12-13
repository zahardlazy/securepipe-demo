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

Picture: everything is done while filming, nothing is patched afterwards. The terminal polls its output every
16 ms, so typed text appears key by key. A fast forward lasts at most 4.5 s on screen (30 % of the wait, at
least 2 s) and slows down over its last stretch. It ends the moment the result is on screen: for a pipeline,
when the console's latest pipeline is the one being waited for and shows Passed or Failed (checked every
0.25 s). The still time after that (the recorder waits a few seconds more) is cut to about 1.5 s. The intro
holds 7 s and each part card 5 s, and their motion plays 1.4 times slower than designed. A terminal switch is
the stage's plain cross-fade with an open / close sound; no popup. Do not dissolve fast-forward pictures: a still
screen followed by a caption change turns into two captions on top of each other for seconds.
No still screen lasts more than about 2.4 s outside the cards: the recorder waits for real things (a console
refresh, a rollout, reading time), so `tighten.py` (record.sh, right after filming) keeps the first 2.4 s of every
still stretch and cuts the rest; both sides of a cut are the same picture. Check a finished video for stills over
the whole length, not at a few chosen moments.
Our card covers the filmed card until the filmed one has faded into the next screen, then fades itself;
fading earlier shows the filmed card's text under ours.
The pass / blocked sound plays when the result appears (the overview's status badge turns green or red, or the
terminal output lands), not when the tag shows up later. Moving text on the cards sits on its own layer (`will-change`) so it
glides instead of snapping from pixel to pixel; never animate `letter-spacing`, it shakes.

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

To change only the cards or the sounds, edit `cards.html`, `cards.js` or `sfx.py` and run
`record.sh finish build` (and `attack`, `aws`), then `record.sh join`: no new recording. To look at the cards
without making a video, run `cards.js` with `PREVIEW=0.6,1.2,4` (the seconds to show).

`record.sh join` also writes the chapters (`chapters.js`) and `securepipe-demo-cover.png`.

## Lessons

- Do not guess events from the picture: a dark console looks like a terminal to a pixel test, and zooms on
  dark pages change too few pixels. Log the events where they happen.
- Measure sounds instead of trusting the code: the first keyboard sound was centred at 5.5 kHz and sounded
  like the click. Now: key about 1.5 kHz, click about 7 kHz.
- One sound per character is wrong when the typing is fast: the runner types 28 characters a second, and a stroke
  for each sounded like a machine gun. Group the keys into bursts and play strokes at a human pace (8 to 11 a
  second, uneven) over the same time. Better still: a real recording (synthesis never sounds like a keyboard).
  The recording is not kept in git: put it at `onprem/tmp/video/keysrc/typing.wav` (mono or stereo, 44.1 kHz);
  without it sfx.py falls back to the synthetic key.
- Check the picture where typing is heard: the runner once stalled about 3 s in the middle of a line, and the
  screen stood still while the keys kept sounding. record.js now cuts such stalls; typing in a terminal that is
  not on screen is silent (the screen does not change during it).
- Dimming a dark page needs about 50% black to be seen; on a light page 35% is enough.
- Cards are drawn as a web page and filmed frame by frame with the animations paused and moved to each
  frame's time: the motion is exact and the same every run, whatever the machine's load.
- A two-line title that slides up inside a mask gets its second line cut mid-way: fade and lift it instead.
