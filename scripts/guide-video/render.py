#!/usr/bin/env python3
"""Render a module's guide video from screen recordings and a JSON spec.

Each module keeps its specs in <module>/docs/guides/<name>.json. A spec lists title
cards and clips; a clip is a piece of a recording, cropped (optionally panned),
sped up or slowed down, with blurred areas, highlight boxes and a caption. See
scripts/guide-video/README.md for the format.

Usage:
  python3 scripts/guide-video/render.py --recordings ~/Desktop tools/hook-me-up/docs/guides/*.json
  python3 scripts/guide-video/render.py --recordings ~/Desktop --stills SPEC   # key frames only

Output (per spec): .build/guides/<module>-<name>.mp4 (1920x1080, 30 fps, H.264, silent),
and the spec's "gif" output when it has one. Needs python3 with Pillow, ffmpeg, ffprobe.
Recordings are never committed: the spec pins each one by duration and size.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

try:
    from PIL import Image, ImageDraw, ImageFilter, ImageFont
except ImportError:  # pragma: no cover
    sys.exit("guide-video: needs Pillow (python3 -m pip install Pillow)")

W, H = 1920, 1080
FPS = 30
FADE = 0.25  # seconds: every scene fades in from, and out to, the plain background
ROOT = Path(__file__).resolve().parents[2]
ENCODE = ["-c:v", "libx264", "-preset", "medium", "-crf", "18", "-pix_fmt", "yuv420p",
          "-profile:v", "high", "-r", str(FPS), "-colorspace", "bt709", "-color_primaries", "bt709",
          "-color_trc", "bt709", "-an"]

# --- Theme -------------------------------------------------------------------------
DEFAULT_THEME = {
    "light": "#1fa6ab", "dark": "#144a8f", "top": "#091a2b", "bottom": "#040b14",
    "accent": "#1a7a9e", "text": "#ffffff", "muted": "#abe6f0", "dim": "#7f97a8",
}

_INTER = ["/usr/share/fonts/opentype/inter/Inter-{}.otf", "/Library/Fonts/Inter-{}.otf",
          "~/Library/Fonts/Inter-{}.otf"]
FONT_CANDIDATES = {
    "bold": [p.format("Bold") for p in _INTER] + [
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"],
    "semibold": [p.format("SemiBold") for p in _INTER] + [
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"],
    "regular": [p.format("Regular") for p in _INTER] + [
        "/System/Library/Fonts/Supplemental/Arial.ttf", "/System/Library/Fonts/Helvetica.ttc",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"],
    "mono": ["/System/Library/Fonts/Menlo.ttc", "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"],
}
_font_cache: dict[tuple[str, int], ImageFont.FreeTypeFont] = {}


def font(kind: str, size: int) -> ImageFont.FreeTypeFont:
    key = (kind, size)
    if key not in _font_cache:
        for path in map(os.path.expanduser, FONT_CANDIDATES[kind]):
            if os.path.exists(path):
                _font_cache[key] = ImageFont.truetype(path, size)
                break
        else:
            sys.exit(f"guide-video: no {kind} font found (looked for {FONT_CANDIDATES[kind]})")
    return _font_cache[key]


def rgb(hex_color: str, alpha: int = 255) -> tuple[int, int, int, int]:
    h = hex_color.lstrip("#")
    return int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), alpha


def fail(message: str) -> None:
    sys.exit(f"guide-video: {message}")


# --- Rich text: `code` spans, wrapping ------------------------------------------------
@dataclass
class Run:
    text: str
    code: bool


def runs_of(text: str) -> list[Run]:
    parts = text.split("`")
    return [Run(p, i % 2 == 1) for i, p in enumerate(parts) if p]


def _tokens(text: str) -> list[Run]:
    """Words (keeping their trailing space) and whole code spans, for wrapping."""
    out: list[Run] = []
    for run in runs_of(text):
        if run.code:
            out.append(run)
            continue
        word = ""
        for ch in run.text:
            word += ch
            if ch == " ":
                out.append(Run(word, False))
                word = ""
        if word:
            out.append(Run(word, False))
    return out


class Rich:
    def __init__(self, kind: str, size: int, color, code_color=None):
        self.f = font(kind, size)
        self.mono = font("mono", int(size * 0.9))
        self.size = size
        self.color = color
        self.code_color = code_color or color

    def width(self, run: Run) -> float:
        if run.code:
            return self.mono.getlength(run.text) + self.size * 0.5
        return self.f.getlength(run.text)

    def wrap(self, text: str, max_width: float) -> list[list[Run]]:
        lines: list[list[Run]] = []
        for paragraph in text.split("\n"):
            line: list[Run] = []
            width = 0.0
            for token in _tokens(paragraph):
                w = self.width(token)
                if line and width + w - (self.f.getlength(" ") if token.text.endswith(" ") else 0) > max_width:
                    lines.append(line)
                    line, width = [], 0.0
                line.append(token)
                width += w
            lines.append(line)
        return lines

    def line_width(self, line: list[Run]) -> float:
        total = sum(self.width(r) for r in line)
        if line and not line[-1].code and line[-1].text.endswith(" "):
            total -= self.f.getlength(" ")
        return total

    def draw_line(self, draw: ImageDraw.ImageDraw, x: float, y: float, line: list[Run]) -> None:
        baseline = y + self.f.getmetrics()[0]
        for run in line:
            if run.code:
                w = self.width(run)
                draw.rounded_rectangle([x, baseline - self.size * 0.92, x + w - self.size * 0.14,
                                        baseline + self.size * 0.30], radius=self.size * 0.2,
                                       fill=(255, 255, 255, 34))
                draw.text((x + self.size * 0.18, baseline), run.text, font=self.mono, fill=self.code_color,
                          anchor="ls")
                x += w
            else:
                draw.text((x, baseline), run.text, font=self.f, fill=self.color, anchor="ls")
                x += self.f.getlength(run.text)

    def draw(self, draw, x, y, text, max_width, line_height=1.3, align="left") -> float:
        """Draw wrapped text with its top at y; returns the y below the last line."""
        for line in self.wrap(text, max_width):
            lx = x
            if align == "center":
                lx = x + (max_width - self.line_width(line)) / 2
            self.draw_line(draw, lx, y, line)
            y += self.size * line_height
        return y

    def height(self, text, max_width, line_height=1.3) -> float:
        return len(self.wrap(text, max_width)) * self.size * line_height


# --- Drawing helpers ------------------------------------------------------------------
class Painter:
    def __init__(self, theme: dict, logo: Image.Image | None, brand: str, guide: str):
        self.t = theme
        self.logo = logo
        self.brand = brand
        self.guide = guide

    def background(self) -> Image.Image:
        top, bottom = rgb(self.t["top"]), rgb(self.t["bottom"])
        grad = Image.new("RGBA", (1, H))
        for y in range(H):
            k = y / (H - 1)
            grad.putpixel((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * k) for i in range(3)) + (255,))
        img = grad.resize((W, H))
        glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        g = ImageDraw.Draw(glow)
        light = rgb(self.t["light"])
        g.ellipse([-500, -700, 1100, 700], fill=light[:3] + (60,))
        glow = glow.filter(ImageFilter.GaussianBlur(220))
        # RGB, so ImageDraw.Draw(img, "RGBA") blends translucent fills into it.
        return Image.alpha_composite(img, glow).convert("RGB")

    def logo_at(self, img: Image.Image, x: int, y: int, size: int) -> None:
        if self.logo is None:
            return
        logo = self.logo.resize((size, size), Image.LANCZOS)
        img.paste(logo, (x, y), logo)

    def top_bar(self, img: Image.Image, step: int | None, steps: list[str]) -> None:
        d = ImageDraw.Draw(img, "RGBA")
        self.logo_at(img, 64, 26, 44)
        name = font("bold", 28)
        x = 124 if self.logo else 64
        d.text((x, 48), self.brand, font=name, fill=rgb(self.t["text"]), anchor="lm")
        x += name.getlength(self.brand) + 14
        d.text((x, 48), "·  " + self.guide, font=font("regular", 28), fill=rgb(self.t["muted"]), anchor="lm")
        if steps:
            # Progress: one dot per step, the current one wide.
            right = W - 64
            gap, dot, wide = 12, 12, 40
            total = sum(wide if (i + 1) == step else dot for i in range(len(steps))) + gap * (len(steps) - 1)
            cx = right - total
            for i in range(len(steps)):
                w = wide if (i + 1) == step else dot
                done = step is not None and i + 1 < step
                color = rgb(self.t["light"]) if (i + 1) == step else (
                    (255, 255, 255, 150) if done else (255, 255, 255, 60))
                d.rounded_rectangle([cx, 42, cx + w, 42 + dot], radius=dot / 2, fill=color)
                cx += w + gap
            if step:
                label = f"Step {step} of {len(steps)}"
                f = font("semibold", 24)
                d.text((right - total - 24, 48), label, font=f, fill=rgb(self.t["muted"]), anchor="rm")

    def caption(self, img: Image.Image, step: int | None, title: str, detail: str) -> None:
        d = ImageDraw.Draw(img, "RGBA")
        x = 80
        top = 902
        if step:
            d.ellipse([x, top + 2, x + 52, top + 54], fill=rgb(self.t["accent"]))
            d.ellipse([x, top + 2, x + 52, top + 54], outline=rgb(self.t["light"]), width=2)
            d.text((x + 26, top + 28), str(step), font=font("bold", 28), fill=rgb(self.t["text"]), anchor="mm")
            x += 76
        width = W - x - 80
        title_rich = Rich("bold", 40, rgb(self.t["text"]))
        y = title_rich.draw(d, x, top + 4, title, width, line_height=1.25)
        if detail:
            Rich("regular", 28, rgb(self.t["muted"])).draw(d, x, y + 8, detail, width, line_height=1.35)


@dataclass
class Box:
    x: int
    y: int
    w: int
    h: int


def fit_box(crop_w: int, crop_h: int, area: Box) -> Box:
    scale = min(area.w / crop_w, area.h / crop_h)
    w = int(round(crop_w * scale / 2)) * 2
    h = int(round(crop_h * scale / 2)) * 2
    return Box(area.x + (area.w - w) // 2, area.y + (area.h - h) // 2, w, h)


CLIP_AREA = Box(80, 112, 1760, 766)
RADIUS = 18


def rounded_mask(w: int, h: int, r: int) -> Image.Image:
    big = Image.new("L", (w * 2, h * 2), 0)
    ImageDraw.Draw(big).rounded_rectangle([0, 0, w * 2 - 1, h * 2 - 1], radius=r * 2, fill=255)
    return big.resize((w, h), Image.LANCZOS)


# --- Cards ------------------------------------------------------------------------------
def draw_title_card(p: Painter, scene: dict) -> Image.Image:
    img = p.background()
    d = ImageDraw.Draw(img, "RGBA")
    y = 190
    if p.logo is not None:
        p.logo_at(img, (W - 220) // 2, y, 220)
        y += 260
    if scene.get("kicker"):
        d.text((W / 2, y + 10), scene["kicker"].upper(), font=font("semibold", 26),
               fill=rgb(p.t["light"]), anchor="mm")
        y += 44
    d.text((W / 2, y + 50), scene["title"], font=font("bold", 92), fill=rgb(p.t["text"]), anchor="mm")
    y += 120
    if scene.get("subtitle"):
        y = Rich("regular", 40, rgb(p.t["muted"])).draw(d, 260, y, scene["subtitle"], W - 520, align="center")
    chips = scene.get("chips", [])
    if chips:
        f = font("semibold", 26)
        pads = 28
        widths = [f.getlength(c) + pads * 2 for c in chips]
        total = sum(widths) + 16 * (len(chips) - 1)
        x = (W - total) / 2
        y += 30
        for chip, w in zip(chips, widths):
            d.rounded_rectangle([x, y, x + w, y + 56], radius=28, fill=(255, 255, 255, 22),
                                outline=(255, 255, 255, 60), width=2)
            d.text((x + w / 2, y + 28), chip, font=f, fill=rgb(p.t["text"]), anchor="mm")
            x += w + 16
    if scene.get("footer"):
        d.text((W / 2, H - 70), scene["footer"], font=font("regular", 26), fill=rgb(p.t["dim"]), anchor="mm")
    return img


def draw_list_card(p: Painter, scene: dict) -> Image.Image:
    img = p.background()
    p.top_bar(img, None, [])
    d = ImageDraw.Draw(img, "RGBA")
    left, right = 150, W - 150
    y = 150
    if scene.get("kicker"):
        d.text((left, y), scene["kicker"].upper(), font=font("semibold", 26), fill=rgb(p.t["light"]))
        y += 50
    y = Rich("bold", 64, rgb(p.t["text"])).draw(d, left, y, scene["title"], right - left, line_height=1.15)
    if scene.get("subtitle"):
        y = Rich("regular", 32, rgb(p.t["muted"])).draw(d, left, y + 8, scene["subtitle"], right - left)
    y += 36
    items = scene.get("items", [])
    columns = scene.get("columns", 1)
    col_w = (right - left - 48 * (columns - 1)) / columns
    label = Rich("bold", 34, rgb(p.t["text"]))
    detail = Rich("regular", 27, rgb(p.t["muted"]))
    code = font("mono", scene.get("code_size", 26))
    start_y = y
    per_col = math.ceil(len(items) / columns)
    for index, item in enumerate(items):
        col = index // per_col
        if index % per_col == 0:
            y = start_y
        x = left + col * (col_w + 48)
        marker = item.get("marker", str(index + 1) if scene.get("numbered") else "")
        text_x = x
        if marker:
            d.ellipse([x, y + 2, x + 46, y + 48], fill=rgb(p.t["accent"]))
            d.text((x + 23, y + 25), marker, font=font("bold", 24), fill=rgb(p.t["text"]), anchor="mm")
            text_x = x + 66
        elif scene.get("bullets", True):
            d.rounded_rectangle([x + 6, y + 16, x + 20, y + 30], radius=4, fill=rgb(p.t["light"]))
            text_x = x + 40
        avail = x + col_w - text_x
        yy = label.draw(d, text_x, y, item["label"], avail, line_height=1.2)
        if item.get("badge"):
            bw = font("semibold", 22).getlength(item["badge"]) + 28
            lw = label.line_width(label.wrap(item["label"], avail)[-1])
            bx, by = text_x + lw + 18, yy - 34 * 1.2 + 2
            d.rounded_rectangle([bx, by, bx + bw, by + 36], radius=18, fill=rgb(p.t["light"], 60),
                                outline=rgb(p.t["light"]), width=2)
            d.text((bx + bw / 2, by + 18), item["badge"], font=font("semibold", 22),
                   fill=rgb(p.t["text"]), anchor="mm")
        if item.get("detail"):
            yy = detail.draw(d, text_x, yy + 4, item["detail"], avail, line_height=1.35)
        for line in item.get("code", []):
            box_h = 50
            d.rounded_rectangle([text_x, yy + 8, x + col_w, yy + 8 + box_h], radius=10, fill=(0, 0, 0, 110),
                                outline=(255, 255, 255, 40), width=1)
            shown = line
            while code.getlength(shown) > (x + col_w - text_x - 40) and len(shown) > 4:
                shown = shown[:-2]
            if shown != line:
                shown = shown[:-1] + "…"
            d.text((text_x + 20, yy + 8 + box_h / 2), shown, font=code, fill=rgb(p.t["text"]), anchor="lm")
            yy += box_h + 10
        y = yy + scene.get("gap", 34)
    if scene.get("footer"):
        Rich("regular", 28, rgb(p.t["dim"])).draw(d, left, H - 110, scene["footer"], right - left)
    return img


def draw_flow_card(p: Painter, scene: dict) -> Image.Image:
    img = p.background()
    p.top_bar(img, None, [])
    d = ImageDraw.Draw(img, "RGBA")
    left, right = 150, W - 150
    y = 150
    if scene.get("kicker"):
        d.text((left, y), scene["kicker"].upper(), font=font("semibold", 26), fill=rgb(p.t["light"]))
        y += 50
    y = Rich("bold", 64, rgb(p.t["text"])).draw(d, left, y, scene["title"], right - left, line_height=1.15)
    nodes = scene["nodes"]
    arrows = scene.get("arrows", [])
    n = len(nodes)
    gap = 150
    node_w = (right - left - gap * (n - 1)) / n
    node_h = 170
    ny = y + 70
    for i, node in enumerate(nodes):
        x = left + i * (node_w + gap)
        highlight = node.get("highlight")
        d.rounded_rectangle([x, ny, x + node_w, ny + node_h], radius=22,
                            fill=rgb(p.t["accent"], 120) if highlight else (255, 255, 255, 18),
                            outline=rgb(p.t["light"]) if highlight else (255, 255, 255, 70), width=3)
        d.text((x + node_w / 2, ny + 62), node["title"], font=font("bold", 34), fill=rgb(p.t["text"]), anchor="mm")
        if node.get("subtitle"):
            Rich("regular", 24, rgb(p.t["muted"])).draw(d, x + 20, ny + 92, node["subtitle"], node_w - 40,
                                                        align="center", line_height=1.25)
        if i < n - 1:
            ax0, ax1 = x + node_w + 14, x + node_w + gap - 14
            for k, (yy, label) in enumerate(((ny + 60, arrows[i][0] if i < len(arrows) else ""),
                                             (ny + 112, arrows[i][1] if i < len(arrows) and len(arrows[i]) > 1 else ""))):
                if not label and k == 1:
                    continue
                color = rgb(p.t["light"])
                if k == 0:
                    d.line([ax0, yy, ax1 - 10, yy], fill=color, width=4)
                    d.polygon([(ax1, yy), (ax1 - 16, yy - 9), (ax1 - 16, yy + 9)], fill=color)
                else:
                    d.line([ax0 + 10, yy, ax1, yy], fill=color, width=4)
                    d.polygon([(ax0, yy), (ax0 + 16, yy - 9), (ax0 + 16, yy + 9)], fill=color)
                if label:
                    d.text(((ax0 + ax1) / 2, yy - 22), label, font=font("semibold", 21),
                           fill=rgb(p.t["muted"]), anchor="mm")
    y = ny + node_h + 70
    detail = Rich("regular", 30, rgb(p.t["muted"]))
    strong = Rich("bold", 30, rgb(p.t["text"]))
    for note in scene.get("notes", []):
        d.rounded_rectangle([left + 6, y + 13, left + 20, y + 27], radius=4, fill=rgb(p.t["light"]))
        head, _, rest = note.partition(" — ")
        if rest:
            strong.draw(d, left + 40, y, head, right - left - 40)
            y = detail.draw(d, left + 40, y + 40, rest, right - left - 40, line_height=1.35) + 22
        else:
            y = detail.draw(d, left + 40, y, note, right - left - 40, line_height=1.35) + 22
    return img


CARDS = {"title": draw_title_card, "list": draw_list_card, "flow": draw_flow_card}


# --- Recordings ----------------------------------------------------------------------
def probe(path: Path) -> tuple[float, int, int]:
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                          "stream=width,height:format=duration", "-of", "json", str(path)],
                         capture_output=True, text=True, check=True)
    info = json.loads(out.stdout)
    stream = info["streams"][0]
    return float(info["format"]["duration"]), int(stream["width"]), int(stream["height"])


def check_recordings(spec: dict, folder: Path) -> dict[str, Path]:
    found = {}
    for key, rec in spec["recordings"].items():
        path = folder / rec["file"]
        if not path.is_file():
            fail(f"missing recording {path} (pass the folder with --recordings)")
        duration, w, h = probe(path)
        ew, eh = (int(v) for v in rec["size"].split("x"))
        if (w, h) != (ew, eh):
            fail(f"{rec['file']} is {w}x{h}, expected {rec['size']}")
        if abs(duration - rec["duration"]) > 0.05:
            fail(f"{rec['file']} lasts {duration:.3f}s, expected {rec['duration']}s (a different recording?)")
        found[key] = path
    return found


# --- Clip scenes ----------------------------------------------------------------------
def clip_duration(scene: dict) -> float:
    return (scene["end"] - scene["start"]) / scene.get("speed", 1) + scene.get("hold", 0)


def scene_duration(scene: dict) -> float:
    return clip_duration(scene) if scene["type"] == "clip" else scene["seconds"]


def ease_expr(a: float, b: float, t0: float, t1: float) -> str:
    """ffmpeg expression moving from a to b between t0 and t1 (smoothstep)."""
    if a == b or t1 <= t0:
        return str(a)
    k = f"clip((t-{t0})/{t1 - t0},0,1)"
    return f"({a}+({b - a})*({k})*({k})*(3-2*({k})))"


def draw_clip_chrome(p: Painter, scene: dict, steps: list[str], box: Box) -> tuple[Image.Image, Image.Image]:
    """The plate under the footage and the overlay above it (badges)."""
    plate = p.background()
    p.top_bar(plate, scene.get("step"), steps)
    # Window shadow.
    shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle([box.x, box.y + 14, box.x + box.w, box.y + box.h + 14],
                                             radius=RADIUS, fill=(0, 0, 0, 150))
    plate = Image.alpha_composite(plate.convert("RGBA"), shadow.filter(ImageFilter.GaussianBlur(26))).convert("RGB")
    d = ImageDraw.Draw(plate, "RGBA")
    d.rounded_rectangle([box.x - 1, box.y - 1, box.x + box.w, box.y + box.h], radius=RADIUS + 1,
                        outline=(255, 255, 255, 50), width=2)
    p.caption(plate, scene.get("step"), scene.get("caption", ""), scene.get("detail", ""))
    over = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    speed = scene.get("speed", 1)
    label = scene.get("badge") or (f"{speed:g}× speed" if speed > 1.01 else "")
    if label:
        f = font("semibold", 22)
        bw = f.getlength(label) + 56
        bx, by = box.x + box.w - bw - 16, box.y + 16
        od = ImageDraw.Draw(over)
        od.rounded_rectangle([bx, by, bx + bw, by + 40], radius=20, fill=(4, 11, 20, 210),
                             outline=rgb(p.t["light"]), width=2)
        tx = bx + 22
        for k in range(2):  # fast-forward glyph
            od.polygon([(tx + k * 9, by + 13), (tx + k * 9 + 9, by + 20), (tx + k * 9, by + 27)],
                       fill=rgb(p.t["light"]))
        od.text((bx + 44, by + 20), label, font=f, fill=rgb(p.t["text"]), anchor="lm")
    return plate, over


def draw_highlights(p: Painter, scene: dict, box: Box) -> list[tuple[Image.Image, float, float]]:
    """One transparent layer per highlight, with its scene-time window."""
    layers = []
    cx, cy, cw, ch = scene["crop"]
    sx, sy = box.w / cw, box.h / ch
    for hl in scene.get("highlights", []):
        x, y, w, h = hl["rect"]
        layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        x0 = box.x + (x - cx) * sx
        y0 = box.y + (y - cy) * sy
        x1, y1 = x0 + w * sx, y0 + h * sy
        glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        ImageDraw.Draw(glow).rounded_rectangle([x0 - 6, y0 - 6, x1 + 6, y1 + 6], radius=14,
                                               outline=rgb(p.t["light"], 200), width=10)
        layer = Image.alpha_composite(layer, glow.filter(ImageFilter.GaussianBlur(10)))
        ImageDraw.Draw(layer).rounded_rectangle([x0 - 6, y0 - 6, x1 + 6, y1 + 6], radius=14,
                                                outline=rgb(p.t["light"]), width=4)
        if hl.get("label"):
            f = font("semibold", 24)
            lw = f.getlength(hl["label"]) + 30
            if hl.get("label_side") == "right":  # beside the box, vertically centred
                lx, ly = x1 + 20, (y0 + y1) / 2 - 20
            else:  # above the box (below when there is no room), left- or right-aligned
                lx = x1 + 6 - lw if hl.get("label_align") == "right" else x0 - 6
                ly = y0 - 52 if y0 - 52 > box.y + 6 else y1 + 14
            lx = min(max(lx, box.x + 8), box.x + box.w - lw - 8)
            ld = ImageDraw.Draw(layer)
            ld.rounded_rectangle([lx, ly, lx + lw, ly + 40], radius=10, fill=rgb(p.t["light"]))
            ld.text((lx + 15, ly + 20), hl["label"], font=f, fill=(4, 11, 20, 255), anchor="lm")
        layers.append((layer, hl.get("from", 0.0), hl.get("to", clip_duration(scene))))
    return layers


def clip_filter(scene: dict, box: Box, n_highlights: int, duration: float) -> str:
    # The input is opened with -ss at the clip's start, so its timestamps start at 0 there.
    start, end = scene["start"], scene["end"]
    speed = scene.get("speed", 1)
    cx, cy, cw, ch = scene["crop"]
    g = f"[0:v]trim=start=0:end={end - start:.4f}"
    for i, b in enumerate(scene.get("blur", [])):
        bx, by, bw, bh = b["rect"]
        enable = ""
        if "from" in b or "to" in b:
            enable = f":enable='between(t,{b.get('from', start) - start:.3f},{b.get('to', end) - start:.3f})'"
        g += (f"[b{i}];[b{i}]split[m{i}][p{i}];[p{i}]crop={bw}:{bh}:{bx}:{by},gblur=sigma=30:steps=3[q{i}];"
              f"[m{i}][q{i}]overlay={bx}:{by}{enable}")
    g += f",setpts=(PTS-STARTPTS)/{speed},fps={FPS}"
    pan = scene.get("pan")
    if pan:
        x_expr = ease_expr(cx, pan["to"][0], pan.get("from", 0), pan.get("until", clip_duration(scene)))
        y_expr = ease_expr(cy, pan["to"][1], pan.get("from", 0), pan.get("until", clip_duration(scene)))
        g += f",crop={cw}:{ch}:x='{x_expr}':y='{y_expr}'"
    else:
        g += f",crop={cw}:{ch}:{cx}:{cy}"
    g += f",scale={box.w}:{box.h}:flags=lanczos,format=rgba"
    g += f",tpad=stop_mode=clone:stop_duration={scene.get('hold', 0) + 1}"
    g += f",trim=duration={duration:.4f},setpts=PTS-STARTPTS[clip];"
    g += "[2:v]format=gray[mask];[clip][mask]alphamerge[win];"
    g += f"[1:v][win]overlay={box.x}:{box.y}:shortest=0[s0];[s0][3:v]overlay=0:0[s1];"
    last = "s1"
    for i in range(n_highlights):
        g += f"[{last}][{5 + i}:v]overlay=0:0[h{i}];"
        last = f"h{i}"
    g += (f"[{last}]format=rgba,fade=t=in:st=0:d={FADE}:alpha=1,"
          f"fade=t=out:st={duration - FADE:.4f}:d={FADE}:alpha=1[faded];"
          f"[4:v][faded]overlay=0:0,format=yuv420p[v]")
    return g


# --- Rendering ------------------------------------------------------------------------
def run(cmd: list[str]) -> None:
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.returncode != 0:
        fail(f"command failed: {' '.join(cmd[:6])}…\n{result.stderr[-2000:]}")


def render_still_scene(img: Image.Image, bg_png: Path, seconds: float, out: Path, work: Path, name: str) -> None:
    png = work / f"{name}.png"
    img.save(png)
    tmp = out.with_suffix(".tmp.mp4")
    g = (f"[1:v]format=rgba,loop=-1:1,trim=duration={seconds:.4f},setpts=PTS-STARTPTS,"
         f"fade=t=in:st=0:d={FADE}:alpha=1,fade=t=out:st={seconds - FADE:.4f}:d={FADE}:alpha=1[c];"
         f"[0:v]loop=-1:1,trim=duration={seconds:.4f},setpts=PTS-STARTPTS[b];[b][c]overlay=0:0,format=yuv420p[v]")
    run(["ffmpeg", "-v", "error", "-y", "-framerate", str(FPS), "-i", str(bg_png), "-framerate", str(FPS),
         "-i", str(png), "-filter_complex", g, "-map", "[v]", "-t", f"{seconds:.4f}", *ENCODE, str(tmp)])
    tmp.rename(out)


def render_clip_scene(p: Painter, scene: dict, steps, recording: Path, bg_png: Path, out: Path,
                      work: Path, name: str) -> None:
    cx, cy, cw, ch = scene["crop"]
    box = fit_box(cw, ch, CLIP_AREA)
    duration = clip_duration(scene)
    plate, over = draw_clip_chrome(p, scene, steps, box)
    plate_png, over_png, mask_png = work / f"{name}-plate.png", work / f"{name}-over.png", work / f"{name}-mask.png"
    plate.save(plate_png)
    over.save(over_png)
    rounded_mask(box.w, box.h, RADIUS).save(mask_png)
    highlights = draw_highlights(p, scene, box)
    hl_inputs = []
    for i, (layer, t0, t1) in enumerate(highlights):
        hp = work / f"{name}-hl{i}.png"
        layer.save(hp)
        hl_inputs.append((hp, t0, t1))
    inputs = ["-ss", f"{scene['start']:.4f}", "-i", str(recording)]
    for png in (plate_png, mask_png, over_png, bg_png):
        inputs += ["-framerate", str(FPS), "-loop", "1", "-t", f"{duration:.4f}", "-i", str(png)]
    for hp, _, _ in hl_inputs:
        inputs += ["-framerate", str(FPS), "-loop", "1", "-t", f"{duration:.4f}", "-i", str(hp)]
    g = clip_filter(scene, box, 0, duration)
    # Highlights fade in and out inside their window.
    if hl_inputs:
        chain = ""
        last = "s1"
        for i, (_, t0, t1) in enumerate(hl_inputs):
            chain += (f"[{5 + i}:v]format=rgba,fade=t=in:st={t0}:d=0.3:alpha=1,"
                      f"fade=t=out:st={max(t0 + 0.3, t1 - 0.3):.3f}:d=0.3:alpha=1[hl{i}];"
                      f"[{last}][hl{i}]overlay=0:0[h{i}];")
            last = f"h{i}"
        g = g.replace(f"[s1];[s1]format=rgba", f"[s1];{chain}[{last}]format=rgba")
    tmp = out.with_suffix(".tmp.mp4")
    run(["ffmpeg", "-v", "error", "-y", *inputs, "-filter_complex", g, "-map", "[v]",
         "-t", f"{duration:.4f}", *ENCODE, str(tmp)])
    tmp.rename(out)


def load_logo(spec: dict, spec_dir: Path) -> Image.Image | None:
    logo = spec.get("logo")
    if not logo:
        return None
    img = Image.open(spec_dir / logo["file"]).convert("RGBA")
    if "crop" in logo:
        x, y, w, h = logo["crop"]
        img = img.crop((x, y, x + w, y + h))
    if logo.get("round"):
        mask = rounded_mask(img.width, img.height, int(img.width * logo["round"]))
        img.putalpha(Image.composite(img.getchannel("A"), Image.new("L", img.size, 0), mask))
    return img


def render(spec_path: Path, recordings: Path, stills: bool, only: list[int] | None, gif_only: bool = False) -> None:
    spec = json.loads(spec_path.read_text())
    spec_dir = spec_path.parent
    module = spec.get("module") or spec_path.parents[2].name
    name = spec.get("name") or spec_path.stem
    theme = {**DEFAULT_THEME, **spec.get("theme", {})}
    painter = Painter(theme, load_logo(spec, spec_dir), spec["brand"], spec["guide"])
    steps = spec.get("steps", [])
    recs = check_recordings(spec, recordings) if any(s["type"] == "clip" for s in spec["scenes"]) else {}

    out_dir = ROOT / ".build" / "guides"
    work = out_dir / f"{module}-{name}"
    if work.exists() and not stills and not gif_only and not only:
        shutil.rmtree(work)
    work.mkdir(parents=True, exist_ok=True)
    bg_png = work / "background.png"
    painter.background().save(bg_png)

    scenes = spec["scenes"]
    total = sum(scene_duration(s) for s in scenes)
    print(f"{spec_path}: {len(scenes)} scenes, {total:.1f}s")

    if stills:
        stills_dir = work / "stills"
        stills_dir.mkdir(exist_ok=True)
        for i, scene in enumerate(scenes):
            if only and i not in only:
                continue
            if scene["type"] != "clip":
                CARDS[scene["type"]](painter, scene).convert("RGB").save(stills_dir / f"{i:02d}.jpg", quality=92)
                continue
            # A frame in the middle of the clip, through the real filter graph.
            single = work / f"scene-{i:02d}.mp4"
            if not single.exists():
                render_clip_scene(painter, scene, steps, recs[scene["recording"]], bg_png, single, work,
                                  f"scene-{i:02d}")
            at = scene.get("still", clip_duration(scene) / 2)
            run(["ffmpeg", "-v", "error", "-y", "-ss", f"{at:.3f}", "-i", str(single), "-frames:v", "1",
                 "-q:v", "2", str(stills_dir / f"{i:02d}.jpg")])
        print(f"stills: {stills_dir}")
        return

    files = []
    for i, scene in enumerate(scenes):
        out = work / f"scene-{i:02d}.mp4"
        if gif_only or (only and i not in only):
            if not out.exists():
                fail(f"{out.name} is missing: run a full render first")
            files.append(out)
            continue
        label = scene.get("caption") or scene.get("title", "")
        print(f"  scene {i + 1}/{len(scenes)} ({scene['type']}, {scene_duration(scene):.1f}s) {label[:60]}")
        if scene["type"] == "clip":
            render_clip_scene(painter, scene, steps, recs[scene["recording"]], bg_png, out, work, f"scene-{i:02d}")
        else:
            render_still_scene(CARDS[scene["type"]](painter, scene), bg_png, scene["seconds"], out, work,
                               f"scene-{i:02d}")
        files.append(out)

    if gif_only:
        make_gif(spec, spec_dir, work, files)
        return
    listing = work / "concat.txt"
    listing.write_text("".join(f"file '{f.name}'\n" for f in files))
    video = out_dir / f"{module}-{name}.mp4"
    tmp = video.with_suffix(".tmp.mp4")
    run(["ffmpeg", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", str(listing), "-c", "copy",
         "-movflags", "+faststart", "-map_metadata", "-1", str(tmp)])
    tmp.rename(video)
    print(f"video: {video}")

    make_gif(spec, spec_dir, work, files)


def make_gif(spec: dict, spec_dir: Path, work: Path, files: list[Path]) -> None:
    gif = spec.get("gif")
    if gif:
        picks = [files[i] for i in gif["scenes"]]
        gl = work / "gif-concat.txt"
        gl.write_text("".join(f"file '{f.name}'\n" for f in picks))
        joined = work / "gif-source.mp4"
        run(["ffmpeg", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", str(gl), "-c", "copy", str(joined)])
        width, fps = gif.get("width", 960), gif.get("fps", 15)
        target = (spec_dir / gif["file"]).resolve()
        tmp_gif = work / "out.gif"
        run(["ffmpeg", "-v", "error", "-y", "-i", str(joined), "-filter_complex",
             f"fps={fps},scale={width}:-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=128:stats_mode=diff[p];"
             f"[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle", str(tmp_gif)])
        size = tmp_gif.stat().st_size
        limit = gif.get("max_bytes", 5_000_000)
        if size > limit:
            fail(f"the GIF is {size} bytes (limit {limit}): lower gif.width or gif.fps")
        shutil.copyfile(tmp_gif, target)
        print(f"gif:   {target} ({size} bytes)")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("specs", nargs="+", type=Path)
    parser.add_argument("--recordings", type=Path, default=Path.home() / "Desktop",
                        help="folder holding the screen recordings (default: ~/Desktop)")
    parser.add_argument("--gif-only", action="store_true", help="rebuild the GIF from the last full render")
    parser.add_argument("--stills", action="store_true", help="render one frame per scene to check layout")
    parser.add_argument("--only", type=lambda v: [int(x) for x in v.split(",")],
                        help="comma-separated scene indexes to (re)draw, e.g. 0,4; the others reuse the last render")
    args = parser.parse_args()
    for tool in ("ffmpeg", "ffprobe"):
        if not shutil.which(tool):
            fail(f"{tool} not found (brew install ffmpeg)")
    for spec in args.specs:
        render(spec.resolve(), args.recordings.expanduser(), args.stills, args.only, args.gif_only)


if __name__ == "__main__":
    main()
