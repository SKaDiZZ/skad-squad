# Guide videos

Short, silent, captioned videos that show what a module does and how to set it up, so
people can tell in a minute whether it is for them. Each module keeps its own specs;
this folder holds the shared renderer.

```text
<module>/docs/guides/<name>.json   What to show: cards, clips, captions (committed)
scripts/guide-video/render.py      Shared renderer (Python 3.9+, Pillow, ffmpeg)
.build/guides/<module>-<name>.mp4  Output, 1920×1080, 30 fps, H.264, no audio (ignored)
```

Screen recordings are never committed. A spec pins each recording by file name,
duration and size, so a re-recorded or renamed file stops the render before anything
is drawn.

## Render

```sh
python3 -m pip install Pillow          # once; ffmpeg from Homebrew: brew install ffmpeg
make guides RECORDINGS=~/Desktop       # every module's specs
python3 scripts/guide-video/render.py --recordings ~/Desktop tools/hook-me-up/docs/guides/usage.json
```

While editing a spec, check the layout before rendering everything:

- `--stills` writes one frame per scene to `.build/guides/<module>-<name>/stills/`
  (the frame at mid-clip, or at the clip's `still` time).
- `--only 4,7` (re)draws those scenes and reuses the rest of the last render, for
  stills or the full video.
- `--gif-only` rebuilds the spec's GIF from the last full render.

Text uses Inter when it is installed (`brew install --cask font-inter`, or the
`Inter-*.otf` files in `~/Library/Fonts`), otherwise Arial/Helvetica and Menlo.

## Spec

```jsonc
{
  "name": "usage",                       // output: .build/guides/<module>-usage.mp4
  "brand": "Hook Me Up",                 // top-left title
  "guide": "Usage guide",
  "logo": { "file": "../images/social-preview.png", "crop": [110, 140, 360, 360], "round": 0.225 },
  "theme": { "light": "#1fa6ab" },       // optional colour overrides (see DEFAULT_THEME)
  "recordings": {
    "usage": { "file": "Screen Recording 2026-11-29 at 16.21.41.mov", "duration": 59.833, "size": "3024x1964" }
  },
  "steps": ["Approve or deny", "Know when it's done", "Answer questions"],
  "gif": { "file": "../images/demo.gif", "scenes": [3, 4, 5], "width": 960, "fps": 12 },
  "scenes": [ /* cards and clips, in order */ ]
}
```

Paths are relative to the spec. Text fields accept `` `code` `` spans.

**Cards** last `seconds`:

| type | fields |
|---|---|
| `title` | `kicker`, `title`, `subtitle`, `chips` (list), `footer` |
| `list` | `kicker`, `title`, `subtitle`, `items` (`label`, `detail`, `badge`, `code` lines), `numbered`, `columns`, `code_size`, `gap`, `footer` |
| `flow` | `kicker`, `title`, `nodes` (`title`, `subtitle`, `highlight`), `arrows` (pairs of labels: forward, back), `notes` (`"Head — rest"`) |

**Clips** cut a recording:

| field | meaning |
|---|---|
| `recording`, `start`, `end` | which recording, in its own seconds |
| `speed` | 8 plays eight times as fast (a badge says so); 0.7 slows reading-heavy moments |
| `hold` | seconds to freeze the last frame |
| `crop` | `[x, y, w, h]` in recording pixels, scaled to fit the window area (1760×766) |
| `pan` | `{ "to": [x, y], "from": s, "until": s }` moves the crop, in scene seconds |
| `step`, `caption`, `detail` | the numbered caption under the window; `step` also lights the progress dots |
| `blur` | `[{ "rect": [x, y, w, h], "from": s, "to": s }]`, recording pixels and seconds |
| `highlights` | `[{ "rect": [x, y, w, h], "label": "…", "from": s, "to": s, "label_align": "right", "label_side": "right" }]`, recording pixels, scene seconds |
| `still` | scene second used by `--stills` |

Every scene fades in from and out to the plain background, so scenes can be reordered
freely.

## Privacy check

Recordings hold names, home-folder paths, other projects and notifications. Pick
crops that leave them out, blur what remains, and after every change look at the
rendered video, not just the stills:

- frames at least every 0.5 s, and
- every frame of the first and last 0.5 s of each clip: windows sliding between Spaces
  or being moved carry text past a fixed crop or blur for a frame or two. Start a clip
  after the window has settled rather than widening the blur.

## Adding guides to a module

1. Record the screen (`⌘⇧5`) using the module day to day. Installation is for agents,
   so modules have no install guide.
2. Write `<module>/docs/guides/usage.json`, starting from Hook Me Up's.
   A good guide opens with what the module is for and who it suits, shows each step
   with one sentence on what is happening, and closes with what you have now and what
   else it can do.
3. Iterate with `--stills`, render, run the privacy check.
4. Embed: drag the MP4 into the module README in GitHub's editor (it uploads it as a
   `user-attachments` link that plays inline); keep GIFs under 5 MB.
