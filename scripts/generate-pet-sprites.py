#!/usr/bin/env python3
"""Draw the rare session pets (cat, frog, ghost, octopus) as sprite sheets (requires Pillow).

    python3 -I scripts/generate-pet-sprites.py                    # rewrite the imagesets
    python3 -I scripts/generate-pet-sprites.py --preview out.png  # also save a contact sheet

The cat also comes in two fixed coats, white with orange patches and black: the same drawing in other colours,
never tinted. Prints each tinted pet's base hue, the value `NotchiSpriteFamily.baseHueDegrees` needs.
"""
import argparse
import colorsys
import json
import math
import statistics
from pathlib import Path

from PIL import Image
from PIL.PngImagePlugin import PngInfo

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "notchi/notchi/Assets.xcassets"

# The other mascots are 64px frames of roughly 2px art pixels, so the pets are drawn on a 32x32 grid.
ART = 32
PX = 2
FRAME = ART * PX
# Shapes are mirrored around the line between art columns 15 and 16.
MID = ART // 2

# Neutral colours survive any session tint: a hue rotation leaves greys where they are.
OUTLINE = (43, 31, 38)
WHITE = (255, 255, 255)
CUE_SHADE = (208, 212, 224)


def hsv(hue, saturation, value):
    return tuple(round(c * 255) for c in colorsys.hsv_to_rgb((hue % 360) / 360, saturation, value))


class Coat:
    """The colours a pet is drawn in. `stripe` paints tabby marks, `ear` the inside of the ears and `lid` closed
    eyes; a coat that is never tinted may mix hues, and `patch` is a second coat painted over each part's patch
    region."""

    def __init__(self, base, dark, light, pale, stripe=None, ear=None, outline=OUTLINE, eye=OUTLINE, lid=OUTLINE,
                 glint=WHITE, nose=OUTLINE, patch=None):
        self.base, self.dark, self.light, self.pale = base, dark, light, pale
        self.stripe = stripe or dark
        self.ear = ear or pale
        self.outline, self.eye, self.lid, self.glint, self.nose = outline, eye, lid, glint, nose
        self.patch = patch


class Palette(Coat):
    """One body hue in four tones, so a tinted pet stays one colour family."""

    def __init__(self, hue, saturation, value):
        super().__init__(
            base=hsv(hue, saturation, value),
            dark=hsv(hue - 6, min(1, saturation + 0.1), value * 0.74),
            light=hsv(hue + 6, saturation * 0.6, min(1, value * 1.1)),
            pale=hsv(hue + 10, saturation * 0.22, 1),
        )


class Part:
    """Pixels on the art grid that move together."""

    def __init__(self):
        self.pixels = {}

    def put(self, color, *points):
        for point in points:
            self.pixels[point] = color
        return self

    def span(self, color, y, x0, x1):
        for x in range(x0, x1 + 1):
            self.pixels[(x, y)] = color
        return self

    def rect(self, color, x0, y0, x1, y1):
        for y in range(y0, y1 + 1):
            self.span(color, y, x0, x1)
        return self

    def rows(self, color, top, spans):
        for index, (x0, x1) in enumerate(spans):
            self.span(color, top + index, x0, x1)
        return self

    def centred(self, color, top, half_widths):
        """Rows mirrored around the middle of the frame, one half-width per row."""
        return self.rows(color, top, [(MID - half, MID - 1 + half) for half in half_widths])

    def both(self, color, *points):
        """Each point and its mirror image."""
        for x, y in points:
            self.pixels[(x, y)] = color
            self.pixels[(ART - 1 - x, y)] = color
        return self

    def rim(self, color, dx, dy, only):
        """Recolour the `only` pixels that face the part's edge in one direction."""
        edge = [p for p, c in self.pixels.items() if c == only and (p[0] + dx, p[1] + dy) not in self.pixels]
        return self.put(color, *edge)

    def footing(self):
        """The part's lowest row, left on the ground while the rest of it rises on a breath."""
        bottom = max(y for _, y in self.pixels)
        part = Part()
        part.pixels = {point: color for point, color in self.pixels.items() if point[1] == bottom}
        return part

    def mirrored(self):
        part = Part()
        part.pixels = {(ART - 1 - x, y): color for (x, y), color in self.pixels.items()}
        return part

    def moved(self, dx, dy):
        part = Part()
        part.pixels = {(x + dx, y + dy): color for (x, y), color in self.pixels.items()}
        return part


def patchable(inside):
    """A part drawn in a coat with a patch takes the pixels `inside(x, y)` selects from the same part drawn in
    the patch colours. The region is in the part's own art pixels, so a patch moves with its part."""
    def decorate(draw):
        def drawn(colors, *args, **kwargs):
            part = draw(colors, *args, **kwargs)
            if colors.patch is not None:
                patch = draw(colors.patch, *args, **kwargs)
                part.pixels.update({point: patch.pixels[point] for point in part.pixels if inside(*point)})
            return part
        return drawn
    return decorate


class Frame:
    """One 64px frame. Parts land at image-pixel offsets, so breathing can move half an art pixel."""

    def __init__(self, outline=OUTLINE):
        self.outline = outline
        self.pixels = {}

    def stamp(self, *placed):
        """Stamp parts as one outlined shape; each is a Part or a (Part, dx, dy) offset in image pixels."""
        fill = {}
        for item in placed:
            part, dx, dy = item if isinstance(item, tuple) else (item, 0, 0)
            for (x, y), color in part.pixels.items():
                for i in range(PX):
                    for j in range(PX):
                        fill[(x * PX + i + dx, y * PX + j + dy)] = color
        # The outline lands on whatever is underneath, which is what separates a paw from the body behind it.
        for x, y in fill:
            for step in range(1, PX + 1):
                for point in ((x - step, y), (x + step, y), (x, y - step), (x, y + step)):
                    if point not in fill:
                        self.pixels[point] = self.outline
        self.pixels.update(fill)
        return self

    def image(self):
        image = Image.new("RGBA", (FRAME, FRAME), (0, 0, 0, 0))
        for (x, y), color in self.pixels.items():
            if not (0 <= x < FRAME and 0 <= y < FRAME):
                raise ValueError(f"pixel {(x, y)} falls outside the frame")
            image.putpixel((x, y), color + (255,))
        return image


# MARK: - Shared pieces

def eyes(part, x, y, style, eye=OUTLINE, lid=OUTLINE, glint=WHITE):
    """A pair of 2x3 eyes; `x` is the left eye's left column and the right eye mirrors it."""
    if style == "closed":
        part.both(lid, (x - 1, y + 1), (x, y + 1), (x + 1, y + 1))
    elif style == "asleep":
        part.both(lid, (x - 1, y + 1), (x, y + 2), (x + 1, y + 2), (x + 2, y + 1))
    elif style == "busy":
        part.both(eye, (x, y + 1), (x + 1, y + 1), (x, y + 2), (x + 1, y + 2))
    else:
        top = y - 1 if style == "wide" else y
        part.both(eye, *[(x + i, row) for i in range(2) for row in range(top, y + 3)])
        part.put(glint, (x, top), (ART - 2 - x, top))


def thinking_bubble(dots):
    """The other mascots' working cue: a speech bubble that fills with dots."""
    bubble = Part()
    bubble.rows(WHITE, 1, [(20, 26), (19, 27), (19, 27), (19, 27), (20, 26), (20, 21), (20, 20)])
    bubble.span(CUE_SHADE, 5, 20, 26)
    bubble.put(OUTLINE, *[(x, 3) for x in {1: (23,), 2: (22, 24), 3: (21, 23, 25)}[dots]])
    return bubble


def alert_badge():
    """The waiting cue. White with a dark mark rather than red, so every tint leaves it alone."""
    badge = Part()
    badge.rows(WHITE, 1, [(22, 24), (21, 25), (20, 26), (20, 26), (20, 26), (21, 25), (22, 24)])
    badge.rim(CUE_SHADE, 0, 1, WHITE)
    badge.put(OUTLINE, (23, 2), (23, 3), (23, 4), (23, 6))
    return badge


def sleep_bubble(count):
    """The sleeping cue: one, two, then three z's climbing to the right."""
    x, y = 12, 6
    bubble = Part()
    for index in range(count):
        left, top = x + index * 5, y - index * 2
        bubble.rect(WHITE, left, top, left + 5, top + 5)
    # Knock the outer corners off, like the rounded bubbles the other mascots sleep under.
    right, top = x + (count - 1) * 5 + 5, y - (count - 1) * 2
    for corner in ((x, y), (right, top), (right, top + 5)):
        del bubble.pixels[corner]
    bubble.put(WHITE, (x, y + 6), (x + 1, y + 6), (x, y + 7))
    for index in range(count):
        left, top = x + 1 + index * 5, y + 1 - index * 2
        bubble.span(OUTLINE, top, left, left + 3).span(OUTLINE, top + 3, left, left + 3)
        bubble.put(OUTLINE, (left + 2, top + 1), (left + 1, top + 2))
    return bubble


BREATH = [0, -1, -1, 0, 1, 1]
DOTS = [1, 1, 2, 2, 3, 3]
BLINK_FRAME = 4
# The badge rests a pixel low so its hop stays inside the frame.
BADGE_HOP = [1, 1, 0, 0, 1, 1]
# Sleepers rise a pixel on the in-breath; the z count reuses DOTS.
SNORE = [0, 0, -1, -1, 0, 0]


# MARK: - Cat

# The white coat's orange patches, in each part's own art pixels: a cap over the ears and eyes split by a
# white blaze down the nose, a patch on the left flank, the tail, and a saddle on the sleeping cat's back.
def in_cap(x, y):
    blaze = y >= 13 and abs(2 * x - (ART - 1)) <= 2 * (y - 13) + 1
    return y <= 16 and not blaze


def in_flank(x, y):
    return x <= 11 and 23 <= y <= 27


def in_saddle(x, y):
    return x >= 17 and y <= 25


def everywhere(x, y):
    return True


@patchable(in_cap)
def cat_head(colors, eye_style):
    head = Part()
    head.centred(colors.base, 12, [7, 8, 9, 9, 9, 9, 9, 9, 8, 7])
    head.both(colors.base, (8, 8), (8, 9), (9, 9), (8, 10), (9, 10), (10, 10), (8, 11), (9, 11), (10, 11), (11, 11),
              (8, 12))
    head.rim(colors.light, 0, -1, colors.base)
    head.rim(colors.dark, 0, 1, colors.base)
    head.both(colors.ear, (9, 10), (9, 11), (10, 11))
    head.put(colors.stripe, (15, 12), (16, 12), (15, 13), (16, 13), (12, 12), (12, 13), (19, 12), (19, 13))
    head.rows(colors.pale, 18, [(13, 18), (12, 19), (13, 18)])
    head.put(colors.nose, (15, 18), (16, 18))
    head.put(colors.dark, (14, 19), (17, 19))
    eyes(head, 10, 15, eye_style, colors.eye, colors.lid, colors.glint)
    return head


@patchable(everywhere)
def cat_tail(colors, sway):
    tail = Part()
    tail.rows(colors.base, 23, [(26 + sway, 27 + sway), (26 + sway, 27 + sway), (26, 28), (26, 28), (25, 27),
                                (25, 27), (22, 26), (22, 26)])
    tail.put(colors.stripe, (26, 26), (27, 26), (28, 26), (25, 28), (26, 28), (27, 28))
    tail.put(colors.pale, (26 + sway, 23), (27 + sway, 23))
    return tail


@patchable(in_flank)
def cat_body(colors):
    body = Part()
    body.centred(colors.base, 21, [6, 7, 7, 7, 7, 7, 8, 8, 8, 8])
    body.rim(colors.dark, 1, 0, colors.base)
    body.rows(colors.pale, 22, [(13, 18), (13, 18), (13, 18), (13, 18), (14, 17)])
    return body


def cat_leg(colors, x, lifted=False):
    bottom = 28 if lifted else 30
    return Part().rect(colors.base, x, 26, x + 2, bottom).span(colors.pale, bottom, x, x + 2)


def cat_sitting(colors, head_dy=0, eye_style="open", sway=0, lifted=None, wave=None):
    """`lifted` is the front leg it kneads with (left or right); `wave` raises the right paw by that offset."""
    frame = Frame(colors.outline)
    frame.stamp(cat_tail(colors, sway))
    frame.stamp(cat_body(colors), (cat_head(colors, eye_style), 0, head_dy))
    frame.stamp(cat_leg(colors, 12, lifted == "left"))
    if wave is None:
        frame.stamp(cat_leg(colors, 17, lifted == "right"))
    else:
        arm = Part().rect(colors.base, 25, 14, 27, 18).rect(colors.base, 23, 19, 26, 21)
        arm.span(colors.pale, 14, 25, 27)
        frame.stamp((arm, 0, wave))
    return frame


@patchable(in_saddle)
def cat_loaf(colors):
    body = Part().rows(colors.base, 22, [(12, 24), (9, 26), (7, 27), (6, 28), (6, 28), (5, 28), (5, 28), (5, 28),
                                         (5, 28)])
    body.rim(colors.light, 0, -1, colors.base)
    body.put(colors.stripe, (17, 23), (18, 23), (20, 24), (21, 24), (23, 25), (24, 25))
    return body


@patchable(everywhere)
def cat_curled_tail(colors):
    tail = Part().rows(colors.base, 27, [(22, 29), (20, 29), (20, 28), (21, 27)])
    tail.put(colors.stripe, (25, 28), (25, 29), (22, 28), (22, 29))
    return tail.put(colors.pale, (20, 28), (20, 29), (21, 29), (21, 30))


def cat_asleep(colors, breath, zs):
    frame = Frame(colors.outline)
    body = cat_loaf(colors)
    tail = cat_curled_tail(colors)
    head = cat_head(colors, "asleep").moved(-5, 9)
    frame.stamp(body.footing(), (body, 0, breath))
    frame.stamp(tail)
    frame.stamp(head.footing(), (head, 0, breath))
    frame.stamp(sleep_bubble(zs))
    return frame


def cat_sheets(colors):
    return {
        "idle": [
            cat_sitting(colors, head_dy=BREATH[i], eye_style="closed" if i == BLINK_FRAME else "open",
                        sway=[0, 1, 1, 0, -1, -1][i])
            for i in range(6)
        ],
        "working": [
            cat_sitting(colors, head_dy=i % 2, eye_style="busy", sway=[1, 1, 0, 0, -1, -1][i],
                        lifted="left" if i % 2 == 0 else "right")
            .stamp(thinking_bubble(DOTS[i]))
            for i in range(6)
        ],
        "waiting": [
            cat_sitting(colors, head_dy=[0, 0, -1, -1, 0, 0][i], eye_style="wide", sway=0,
                        wave=[0, -2, -3, -2, 0, 1][i])
            .stamp((alert_badge(), 0, BADGE_HOP[i]))
            for i in range(6)
        ],
        "sleeping": [cat_asleep(colors, SNORE[i], DOTS[i]) for i in range(6)],
    }


# MARK: - Frog

def frog_body(colors, eye_style):
    """`eye_style` is open, closed or alert; alert eyes sit a row higher and look up."""
    body = Part()
    bump_top = 10 if eye_style == "alert" else 11
    body.both(colors.base, *[(x, bump_top) for x in range(8, 12)],
              *[(x, y) for x in range(7, 13) for y in range(bump_top + 1, 14)])
    body.centred(colors.base, 14, [8, 9, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 10, 9, 9, 9])
    body.rim(colors.light, 0, -1, colors.base)
    body.rim(colors.dark, 0, 1, colors.base)
    body.centred(colors.pale, 21, [5, 6, 6, 6, 6, 6, 6, 6, 5])
    body.span(OUTLINE, 19, 9, 22)
    body.both(OUTLINE, (8, 18))
    body.both(colors.dark, (14, 16), (7, 22), (8, 24))
    if eye_style == "closed":
        body.both(OUTLINE, *[(x, 13) for x in range(8, 12)])
    else:
        body.both(WHITE, *[(x, y) for x in range(8, 12) for y in range(bump_top + 1, 14)])
        body.both(OUTLINE, *[(x, y) for x in (9, 10) for y in (bump_top + 1, bump_top + 2)])
    return body


def frog_pouch(colors, size):
    """The throat a frog blows up when it calls: its way of asking for attention."""
    pouch = Part().centred(colors.pale, 20, [size, size + 1, size + 2, size + 2, size + 1, size])
    pouch.put(WHITE, (MID - size, 21), (MID - size - 1, 22))
    pouch.rim(colors.light, 0, 1, colors.pale)
    return pouch


def frog_haunch(colors):
    haunch = Part().rows(colors.base, 23, [(4, 7), (3, 8), (3, 8), (3, 8), (3, 8), (3, 8), (2, 9), (2, 9)])
    haunch.rim(colors.light, 0, -1, colors.base)
    haunch.put(colors.dark, (2, 30), (4, 30), (6, 30), (8, 30))
    return haunch


def frog_foot(colors, x):
    return Part().rect(colors.base, x, 27, x + 2, 30).span(colors.dark, 30, x, x + 2)


def frog_sitting(colors, body_dy=0, lift=0, eye_style="open", pouch=0):
    frame = Frame()
    frame.stamp((frog_body(colors, eye_style), 0, body_dy + lift))
    if pouch:
        frame.stamp((frog_pouch(colors, pouch), 0, body_dy + lift))
    haunch = frog_haunch(colors)
    frame.stamp((haunch, 0, lift))
    frame.stamp((haunch.mirrored(), 0, lift))
    frame.stamp((frog_foot(colors, 11), 0, lift))
    frame.stamp((frog_foot(colors, 18), 0, lift))
    return frame


def frog_asleep(colors, breath, zs):
    frame = Frame()
    body = Part()
    body.both(colors.base, *[(x, 20) for x in range(8, 12)], *[(x, 21) for x in range(7, 13)])
    body.centred(colors.base, 22, [9, 11, 12, 12, 12, 12, 12, 12, 12])
    body.rim(colors.light, 0, -1, colors.base)
    body.centred(colors.pale, 28, [7, 7, 6])
    body.span(OUTLINE, 26, 8, 23)
    body.both(OUTLINE, *[(x, 22) for x in range(8, 12)])
    body.both(colors.dark, (14, 24), (6, 25))
    frame.stamp(body.footing(), (body, 0, breath))
    foot = Part().rows(colors.base, 27, [(2, 5), (1, 6), (1, 7), (1, 7)]).put(colors.dark, (1, 30), (3, 30), (5, 30))
    frame.stamp(foot)
    frame.stamp(foot.mirrored())
    frame.stamp(sleep_bubble(zs))
    return frame


def frog_sheets(colors):
    return {
        "idle": [
            frog_sitting(colors, body_dy=BREATH[i], eye_style="closed" if i == BLINK_FRAME else "open")
            for i in range(6)
        ],
        "working": [
            frog_sitting(colors, lift=[0, -2, -3, -2, 0, 0][i], body_dy=[0, 0, 0, 0, 1, 0][i])
            .stamp(thinking_bubble(DOTS[i]))
            for i in range(6)
        ],
        "waiting": [
            frog_sitting(colors, eye_style="alert", pouch=[3, 3, 4, 4, 3, 3][i])
            .stamp((alert_badge(), 0, BADGE_HOP[i]))
            for i in range(6)
        ],
        "sleeping": [frog_asleep(colors, SNORE[i], DOTS[i]) for i in range(6)],
    }


# MARK: - Ghost

def ghost_top(colors, eye_style, mouth, rows=19):
    top = Part()
    top.centred(colors.base, 10, ([3, 5, 7, 8, 8] + [9] * 14)[:rows])
    top.rim(colors.light, 0, -1, colors.base)
    top.rim(colors.light, -1, 0, colors.base)
    top.rim(colors.dark, 1, 0, colors.base)
    top.both(colors.dark, (9, 19), (10, 19))
    eyes(top, 11, 15, eye_style)
    if mouth == "open":
        top.rect(OUTLINE, 15, 20, 16, 21)
    elif mouth == "smile":
        top.put(OUTLINE, (14, 20), (15, 21), (16, 21), (17, 20))
    return top


def ghost_hem(colors, wave):
    """The scalloped hem that stays on the ground; `wave` picks which of its two ripples shows."""
    hem = Part()
    scallops = [(7, 10), (13, 18), (21, 24)] if wave == 0 else [(7, 8), (11, 14), (17, 20), (23, 24)]
    for x0, x1 in scallops:
        hem.rect(colors.base, x0, 28, x1, 29)
        narrow = 1 if x1 - x0 > 2 else 0
        hem.span(colors.dark, 30, x0 + narrow, x1 - narrow)
    hem.put(colors.light, (7, 28), (7, 29))
    hem.put(colors.dark, (24, 28), (24, 29))
    return hem


def ghost_arm(colors, raised):
    if raised:
        arm = Part().rect(colors.base, 4, 13, 5, 16).put(colors.base, (6, 15), (6, 16))
        return arm.put(colors.light, (4, 13), (5, 13))
    return Part().rect(colors.base, 5, 18, 6, 21).put(colors.light, (5, 18), (6, 18))


def ghost_floating(colors, top_dy=0, eye_style="open", mouth="smile", wave=0, left_up=False, right_up=False):
    frame = Frame()
    # The top overlaps the hem by a row so lifting it opens no gap; sinking drops that row instead.
    top = ghost_top(colors, eye_style, mouth, rows=18 if top_dy > 0 else 19)
    frame.stamp(
        (ghost_arm(colors, left_up), 0, top_dy),
        (ghost_arm(colors, right_up).mirrored(), 0, top_dy),
        (top, 0, top_dy),
        ghost_hem(colors, wave),
    )
    return frame


def ghost_asleep(colors, breath, zs):
    frame = Frame()
    puddle = Part().centred(colors.base, 28, [12, 13, 13])
    puddle.put(colors.dark, *[(x, 30) for x in range(4, 28, 3)])
    top = Part().centred(colors.base, 19, [4, 7, 9, 10, 11, 11, 11, 11, 11, 11])
    top.rim(colors.light, 0, -1, colors.base)
    top.rim(colors.dark, 1, 0, colors.base)
    top.both(colors.dark, (8, 26), (9, 26))
    eyes(top, 11, 23, "asleep")
    top.put(OUTLINE, (15, 26), (16, 26))
    frame.stamp(puddle, (top, 0, breath))
    frame.stamp(sleep_bubble(zs))
    return frame


def ghost_sheets(colors):
    return {
        "idle": [
            ghost_floating(colors, top_dy=BREATH[i], eye_style="closed" if i == BLINK_FRAME else "open",
                           wave=[0, 0, 0, 1, 1, 1][i])
            for i in range(6)
        ],
        "working": [
            ghost_floating(colors, top_dy=-(i % 2), eye_style="busy", mouth="none", wave=i % 2,
                           left_up=i % 2 == 0, right_up=i % 2 == 1)
            .stamp(thinking_bubble(DOTS[i]))
            for i in range(6)
        ],
        "waiting": [
            ghost_floating(colors, top_dy=[0, 0, -1, -1, 0, 0][i], eye_style="wide", mouth="open",
                           wave=[0, 0, 0, 1, 1, 1][i], left_up=True, right_up=True)
            .stamp((alert_badge(), 0, BADGE_HOP[i]))
            for i in range(6)
        ],
        "sleeping": [ghost_asleep(colors, SNORE[i], DOTS[i]) for i in range(6)],
    }


# MARK: - Octopus

def octopus_head(colors, eye_style, mouth="smile"):
    head = Part()
    head.centred(colors.base, 9, [5, 7, 8, 9, 10, 10, 10, 10, 10, 10, 10, 10, 10, 9, 8])
    head.rim(colors.light, 0, -1, colors.base)
    head.rim(colors.dark, 0, 1, colors.base)
    head.put(colors.light, (10, 11), (11, 11), (9, 12), (10, 12), (9, 13))
    head.both(colors.dark, (8, 20), (9, 20))
    eyes(head, 10, 16, eye_style)
    if mouth == "open":
        head.rect(OUTLINE, 15, 20, 16, 21)
    else:
        head.put(OUTLINE, (15, 20), (16, 20))
    return head


def octopus_side_arm(colors, pose):
    """The left outer arm; the right one is its mirror. `pose` is down, up, wave or wave2."""
    arm = Part()
    if pose == "up":
        arm.rows(colors.base, 24, [(2, 8), (3, 7), (4, 6)]).rect(colors.base, 2, 22, 3, 23).rect(colors.base, 6, 23, 8, 23)
        arm.put(colors.pale, (2, 22), (3, 22))
    elif pose == "wave":
        arm.rows(colors.base, 15, [(2, 4), (2, 4), (2, 4), (3, 5), (3, 5), (4, 6), (4, 7), (5, 8), (6, 8)])
        arm.put(colors.pale, (2, 15), (3, 15))
    elif pose == "wave2":
        arm.rows(colors.base, 15, [(1, 3), (1, 3), (2, 4), (2, 4), (3, 5), (4, 6), (4, 7), (5, 8), (6, 8)])
        arm.put(colors.pale, (1, 15), (2, 15))
    else:
        arm.rows(colors.base, 23, [(6, 8), (5, 8), (5, 8), (4, 7), (4, 7), (3, 6), (2, 5), (2, 5)])
        arm.put(colors.pale, (2, 30), (4, 30))
    return arm


def octopus_leg(colors, x, lifted):
    """One of the three arms it stands on, four art pixels wide from column `x`."""
    bottom = 27 if lifted else 30
    leg = Part().rect(colors.base, x, 22, x + 3, bottom - 1).span(colors.base, bottom, x + 1, x + 2)
    return leg.put(colors.pale, (x, bottom - 1), (x + 3, bottom - 1))


def octopus_standing(colors, head_dy=0, eye_style="open", mouth="smile", sides=("down", "down"),
                     lifted=(False, False, False)):
    frame = Frame()
    frame.stamp(octopus_side_arm(colors, sides[0]))
    frame.stamp(octopus_side_arm(colors, sides[1]).mirrored())
    for x, is_lifted in zip((9, 14, 19), lifted):
        frame.stamp(octopus_leg(colors, x, is_lifted))
    frame.stamp((octopus_head(colors, eye_style, mouth), 0, head_dy))
    return frame


def octopus_asleep(colors, breath, zs):
    frame = Frame()
    for x0 in (2, 9, 17, 24):
        arm = Part().rect(colors.base, x0, 28, x0 + 5, 30)
        arm.put(colors.pale, (x0 + 1, 30), (x0 + 3, 30))
        frame.stamp(arm)
    head = Part().centred(colors.base, 19, [5, 8, 10, 11, 12, 12, 12, 12, 12, 11])
    head.rim(colors.light, 0, -1, colors.base)
    head.rim(colors.dark, 0, 1, colors.base)
    head.put(colors.light, (9, 21), (10, 21), (8, 22))
    head.both(colors.dark, (7, 26), (8, 26))
    eyes(head, 10, 23, "asleep")
    head.put(OUTLINE, (15, 26), (16, 26))
    frame.stamp((head, 0, breath))
    frame.stamp(sleep_bubble(zs))
    return frame


def octopus_sheets(colors):
    return {
        "idle": [
            octopus_standing(colors, head_dy=BREATH[i], eye_style="closed" if i == BLINK_FRAME else "open",
                             sides=("down", "down") if i < 3 else ("up", "down"))
            for i in range(6)
        ],
        "working": [
            octopus_standing(colors, head_dy=i % 2, eye_style="busy",
                             sides=("up", "down") if i % 2 == 0 else ("down", "up"),
                             lifted=(True, False, True) if i % 2 == 0 else (False, True, False))
            .stamp(thinking_bubble(DOTS[i]))
            for i in range(6)
        ],
        "waiting": [
            octopus_standing(colors, head_dy=[0, 0, -1, -1, 0, 0][i], eye_style="wide", mouth="open",
                             sides=("wave" if i in (0, 1, 4, 5) else "wave2", "down"))
            .stamp((alert_badge(), 0, BADGE_HOP[i]))
            for i in range(6)
        ],
        "sleeping": [octopus_asleep(colors, SNORE[i], DOTS[i]) for i in range(6)],
    }


ORANGE_CAT = Palette(28, 0.74, 0.95)

# Fur stays white where a coloured coat has stripes; the patches are the orange cat's own colours.
WHITE_CAT = Coat(base=(238, 236, 232), dark=(192, 190, 206), light=WHITE, pale=(252, 246, 242),
                 stripe=(238, 236, 232), patch=ORANGE_CAT)

# A near-black outline keeps the silhouette and the lines between paw and body; grey-violet fur under a cool
# rim light keeps it from melting into the notch, and amber eyes and a pink nose keep the face.
BLACK_CAT = Coat(base=(62, 60, 80), dark=(40, 38, 54), light=(112, 110, 142), pale=(86, 84, 108),
                 stripe=(62, 60, 80), ear=(150, 104, 128), outline=(14, 12, 20), eye=(236, 208, 72),
                 lid=(150, 148, 176), nose=(226, 140, 160))

PETS = {
    "cat": lambda: cat_sheets(ORANGE_CAT),
    "catWhite": lambda: cat_sheets(WHITE_CAT),
    "catBlack": lambda: cat_sheets(BLACK_CAT),
    "frog": lambda: frog_sheets(Palette(108, 0.66, 0.78)),
    "ghost": lambda: ghost_sheets(Palette(262, 0.6, 0.97)),
    "octopus": lambda: octopus_sheets(Palette(344, 0.64, 0.95)),
}

# Coats drawn in fixed colours. The app never tints them, so they have no base hue.
UNTINTED = {"catWhite", "catBlack"}


# MARK: - Output

def sheet(frames):
    image = Image.new("RGBA", (FRAME * len(frames), FRAME), (0, 0, 0, 0))
    for index, frame in enumerate(frames):
        image.paste(frame.image(), (index * FRAME, 0))
    return image


def save_sheet(name, image):
    directory = ASSETS / f"{name}.imageset"
    directory.mkdir(parents=True, exist_ok=True)
    srgb = PngInfo()
    srgb.add(b"sRGB", bytes([0]))
    image.save(directory / "sprite_sheet.png", pnginfo=srgb)
    (directory / "Contents.json").write_text(json.dumps({
        "images": [{"filename": "sprite_sheet.png", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
        "properties": {"preserves-vector-representation": False},
    }, indent=2, separators=(",", " : ")) + "\n")


def base_hue(images):
    """Median hue of the saturated, bright pixels: how the other families' base hues were measured."""
    hues = []
    for image in images:
        data = image.tobytes()
        for red, green, blue, alpha in (data[i:i + 4] for i in range(0, len(data), 4)):
            hue, saturation, value = colorsys.rgb_to_hsv(red / 255, green / 255, blue / 255)
            if alpha == 255 and saturation >= 0.5 and value >= 0.5:
                hues.append(hue * 360)
    return statistics.median(hues)


def hue_rotated(image, degrees):
    """SwiftUI's `.hueRotation`, which is the SVG hueRotate colour matrix applied to sRGB values."""
    cos, sin = math.cos(math.radians(degrees)), math.sin(math.radians(degrees))
    matrix = [
        (0.213 + cos * 0.787 - sin * 0.213, 0.715 - cos * 0.715 - sin * 0.715, 0.072 - cos * 0.072 + sin * 0.928),
        (0.213 - cos * 0.213 + sin * 0.143, 0.715 + cos * 0.285 + sin * 0.140, 0.072 - cos * 0.072 - sin * 0.283),
        (0.213 - cos * 0.213 - sin * 0.787, 0.715 - cos * 0.715 + sin * 0.715, 0.072 + cos * 0.928 + sin * 0.072),
    ]
    rotated = image.copy()
    for x in range(image.width):
        for y in range(image.height):
            *rgb, alpha = image.getpixel((x, y))
            mixed = [max(0, min(255, round(sum(m * c for m, c in zip(row, rgb))))) for row in matrix]
            rotated.putpixel((x, y), (*mixed, alpha))
    return rotated


# The session colours' hues (`ClaudeAccountColor.hueDegrees`) the preview tints with.
PREVIEW_TINTS = {"blue": 211.3, "green": 128.6}


def backdrops(width):
    """What an untinted coat is drawn over: the black notch, then the island's grass, ground and water, each
    at the size the island paints it (the grass shrunk to 80pt tall, the 16px tiles doubled)."""
    grass = Image.open(ASSETS / "GrassIsland.imageset/grass.png").convert("RGBA").resize((80, 80), Image.LANCZOS)
    tiles = [grass.crop((0, 8, 80, 8 + FRAME))]
    for name in ("IslandGround", "IslandWater0"):
        tile = Image.open(ASSETS / f"{name}.imageset/background.png").convert("RGBA")
        tiles.append(tile.resize((tile.width * 2, tile.height * 2), Image.NEAREST))
    rows = [Image.new("RGBA", (width, FRAME), (0, 0, 0, 255))]
    for tile in tiles:
        row = Image.new("RGBA", (width, FRAME))
        for x in range(0, width, tile.width):
            for y in range(0, FRAME, tile.height):
                row.paste(tile, (x, y))
        rows.append(row)
    return rows


def preview(sheets_by_pet, hues, scale=3):
    """Every sheet on a dark background, then each pet's idle sheet in two session colours, or for a coat that
    is never tinted, over each background it can stand on."""
    rows = []
    for pet, sheets in sheets_by_pet.items():
        rows += list(sheets.values())
        if pet in UNTINTED:
            for backdrop in backdrops(sheets["idle"].width):
                backdrop.alpha_composite(sheets["idle"])
                rows.append(backdrop)
        else:
            rows += [hue_rotated(sheets["idle"], tint - hues[pet]) for tint in PREVIEW_TINTS.values()]
    canvas = Image.new("RGBA", (max(row.width for row in rows), FRAME * len(rows)), (22, 22, 28, 255))
    for index, row in enumerate(rows):
        canvas.alpha_composite(row, (0, index * FRAME))
    return canvas.resize((canvas.width * scale, canvas.height * scale), Image.NEAREST)


def same_outline(sheets, reference):
    """A coat recolours the cat; any pixel it adds or drops would make it a different drawing."""
    return all(sheets[task].getchannel("A").tobytes() == reference[task].getchannel("A").tobytes()
               for task in reference)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--preview", type=Path, help="also save a contact sheet of every frame to this PNG")
    arguments = parser.parse_args()

    sheets_by_pet, hues = {}, {}
    for pet, draw in PETS.items():
        sheets_by_pet[pet] = {task: sheet(frames) for task, frames in draw().items()}
        for task, image in sheets_by_pet[pet].items():
            save_sheet(f"{pet}_{task}_neutral", image)
        if pet in UNTINTED:
            if not same_outline(sheets_by_pet[pet], sheets_by_pet["cat"]):
                raise SystemExit(f"{pet} is not drawn pixel for pixel like the cat")
            print(f"{pet}: fixed colours, never tinted")
        else:
            hues[pet] = base_hue(sheets_by_pet[pet].values())
            print(f"{pet}: base hue {hues[pet]:.0f}")

    if arguments.preview:
        preview(sheets_by_pet, hues).save(arguments.preview)
