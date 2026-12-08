"""Link-preview pictures with the latest result (8 Dec 2026).

When someone shares a game page (missingnumbers.bz/boledo/ etc.) on WhatsApp or Facebook, the preview
card shows this picture: the game, the draw date and the winning numbers. One picture per game and
language, saved as og/<game>.jpg and og/<game>-es.jpg; build_game_pages.py runs this after each result
and points each game page's og:image at it (with ?v=<draw date> so apps fetch the new one).

Needs Pillow (pip install pillow). Without it the pages keep the old generic picture.
    python scripts/build_share_images.py            # all games, latest draws
    python scripts/build_share_images.py --samples  # design samples A/B/C into og/samples/
"""
import datetime
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
W, H, SS = 1200, 630, 2           # picture size, drawn at 2x then reduced for smooth edges
FONT = ROOT / "scripts" / "fonts"   # plain .ttf copies of the site fonts (any Pillow can read them)

GAMES = {   # colours = the ball colours in app.css ([data-game=...] --b-hi/main/deep)
    "boledo":   {"label": "Boledo",         "slug": "boledo",         "time": "9:00 pm", "c": ("#fff3a8", "#f7c600", "#c98f00")},
    "lottery":  {"label": "Sunday Jackpot", "slug": "sunday-jackpot", "time": "10:00 am", "c": ("#ffaaa0", "#dd2f2f", "#961616")},
    "fantasy5": {"label": "Fantasy 5",      "slug": "fantasy-5",      "time": "8:00 pm", "c": ("#a6f0c4", "#1fa35a", "#0d6534")},
    "pick3":    {"label": "Pick 3",         "slug": "pick-3",         "time": "8:30 pm", "c": ("#dcbcff", "#8a4ad6", "#4f2589")},
}
DAYS = {"en": ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], "es": ["lun", "mar", "mié", "jue", "vie", "sáb", "dom"]}
MONTHS = {"en": ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"],
          "es": ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"]}
WORDS = {"en": {"latest": "Latest result", "prizes": ["1st", "2nd", "3rd"], "letter": "Letter", "fine": "Every draw is random. Independent tracker."},
         "es": {"latest": "Último resultado", "prizes": ["1er", "2do", "3er"], "letter": "Letra", "fine": "Cada sorteo es al azar. Sitio independiente."}}


def hexrgb(h):
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))


def mix(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def day_text(iso, lang, game):
    d = datetime.date.fromisoformat(iso)
    if lang == "es":
        return f"{DAYS['es'][d.weekday()]} {d.day} de {MONTHS['es'][d.month - 1]} de {d.year} · {GAMES[game]['time']}"
    return f"{DAYS['en'][d.weekday()]}, {MONTHS['en'][d.month - 1]} {d.day}, {d.year} · {GAMES[game]['time']}"


def ball_labels(game, d):
    """What goes on the balls, in the order the site shows them."""
    n = [str(x) for x in d["nums"]]
    if game == "boledo":
        return [n[0].zfill(2)]
    if game == "pick3":
        return n
    if game == "fantasy5":
        o = d.get("order")
        if isinstance(o, list) and sorted(str(x).zfill(2) for x in o) == sorted(x.zfill(2) for x in n):
            n = [str(x) for x in o]
        return [x.zfill(2) for x in n]
    return [x.zfill(4) for x in n]      # Sunday Jackpot: 1st, 2nd, 3rd prize


class Painter:
    def __init__(self, Image, ImageDraw, ImageFont):
        self.Image, self.ImageDraw, self.ImageFont = Image, ImageDraw, ImageFont
        self._f = {}

    def font(self, name, size):
        k = (name, size)
        if k not in self._f:
            self._f[k] = self.ImageFont.truetype(str(FONT / name), size * SS)
        return self._f[k]

    def gradient(self, top, bottom):
        img = self.Image.new("RGB", (W * SS, H * SS), bottom)
        dr = self.ImageDraw.Draw(img)
        a, b = hexrgb(top), hexrgb(bottom)
        for y in range(H * SS):
            dr.line([(0, y), (W * SS, y)], fill=mix(a, b, y / (H * SS)))
        return img

    def ball(self, img, cx, cy, r, label, colours, ink="#1b1b1b"):
        """A lottery ball like the site's: shaded colour ball with a white centre and the number."""
        hi, main, deep = (hexrgb(c) for c in colours)
        S = SS
        cx, cy, r = cx * S, cy * S, r * S
        shadow = self.Image.new("L", img.size, 0)
        self.ImageDraw.Draw(shadow).ellipse([cx - r, cy - r + r * .14, cx + r, cy + r + r * .14], fill=110)
        from PIL import ImageFilter
        shadow = shadow.filter(ImageFilter.GaussianBlur(r * .18))
        img.paste((0, 18, 50), (0, 0), shadow)
        dr = self.ImageDraw.Draw(img)
        steps = 60
        for i in range(steps):            # outer (deep) to inner (light), centre drifts to the top-left
            t = i / (steps - 1)
            rr = r * (1 - t * .9)
            ox, oy = cx - r * .32 * t, cy - r * .38 * t
            col = mix(deep, main, min(1, t / .55)) if t < .55 else mix(main, hi, (t - .55) / .45)
            dr.ellipse([ox - rr, oy - rr, ox + rr, oy + rr], fill=col)
        dr.ellipse([cx - r * .6, cy - r * .6, cx + r * .6, cy + r * .6], fill=(255, 255, 255))
        size = int(r / S * (.5 if len(label) > 2 else .62))
        f = self.font("barlow-700.ttf", size)
        dr.text((cx, cy + r * .03), label, font=f, fill=ink, anchor="mm")

    def text(self, img, xy, s, name, size, fill, anchor="la"):
        self.ImageDraw.Draw(img).text((xy[0] * SS, xy[1] * SS), s, font=self.font(name, size), fill=fill, anchor=anchor)

    def width(self, s, name, size):
        return self.ImageDraw.Draw(self.Image.new("RGB", (1, 1))).textlength(s, font=self.font(name, size)) / SS

    def brand(self, img, x, y, size, light=False, anchor="l"):
        a, b = "Missing ", "Numbers"
        wa, wb = self.width(a, "outfit-800.ttf", size), self.width(b, "outfit-800.ttf", size)
        if anchor == "m":
            x -= (wa + wb) / 2
        self.text(img, (x, y), a, "outfit-800.ttf", size, "#0a3a80" if light else "#ffffff", "ls")
        self.text(img, (x + wa, y), b, "outfit-800.ttf", size, "#c98d00" if light else "#fec207", "ls")

    def balls(self, img, game, d, cx, cy, maxw, lang, light=False):
        labels = ball_labels(game, d)
        col = GAMES[game]["c"]
        if game == "lottery":           # three rows of four digits, with 1st / 2nd / 3rd
            r, gap, rowh = 40, 92, 104
            top = cy - rowh
            for row, num in enumerate(labels[:3]):
                y = top + row * rowh
                x0 = cx - gap * 1.5 + 30
                self.text(img, (x0 - 76, y), WORDS[lang]["prizes"][row], "barlow-condensed-700.ttf", 34,
                          "#43557a" if light else "#c9d5ea", "rm")
                for i, dg in enumerate(num):
                    self.ball(img, x0 + i * gap, y, r, dg, col)
            return
        letter = d.get("letter") if game == "fantasy5" else None
        items = labels + ([letter] if letter else [])
        r = {1: 135, 3: 92}.get(len(items), 66)
        gap = min(r * 2.3, maxw / max(1, len(items)))
        r = min(r, gap / 2.3)
        x1 = cx - gap * (len(items) - 1) / 2
        for i, l in enumerate(items):
            c = ("#ffffff", "#e9e2cf", "#9a917a") if (letter and i == len(items) - 1) else col
            self.ball(img, x1 + i * gap, cy, r, l, c)


def render(P, game, d, lang, variant="A"):
    g = GAMES[game]
    w = WORDS[lang]
    url = "missingnumbers.bz/" + ("es/" if lang == "es" else "") + g["slug"]
    if variant == "A":                  # brand blue, gold frame, balls centre
        img = P.gradient("#1f67c9", "#0a3a80")
        P.ImageDraw.Draw(img).rounded_rectangle([28 * SS, 28 * SS, (W - 28) * SS, (H - 28) * SS], 36 * SS,
                                                outline=(233, 196, 106), width=5 * SS)
        P.brand(img, 72, 112, 50)
        P.text(img, (W - 72, 112), g["label"].upper(), "barlow-condensed-800.ttf", 58, "#f6cd5c", "rs")
        P.text(img, (72, 160), w["latest"] + " · " + day_text(d["date"], lang, game), "barlow-500.ttf", 32, "#f7f0dc", "ls")
        P.balls(img, game, d, W / 2, 360, 1000, lang)
        P.text(img, (72, H - 62), url, "barlow-700.ttf", 34, "#fec207", "ls")
        # the small print only if it fits beside the address (long Spanish addresses leave no room)
        if 72 + P.width(url, "barlow-700.ttf", 34) + 32 + P.width(w["fine"], "barlow-500.ttf", 24) <= W - 72:
            P.text(img, (W - 72, H - 62), w["fine"], "barlow-500.ttf", 24, "#c9d5ea", "rs")
    elif variant == "B":                # light cream, blue type
        img = P.gradient("#fffaf0", "#f3ead2")
        dr = P.ImageDraw.Draw(img)
        dr.rectangle([0, 0, W * SS, 14 * SS], fill=hexrgb(g["c"][1]))
        P.brand(img, W / 2, 104, 54, light=True, anchor="m")
        P.text(img, (W / 2, 166), g["label"].upper() + "  ·  " + day_text(d["date"], lang, game), "barlow-condensed-700.ttf", 38, "#0a3a80", "ms")
        P.balls(img, game, d, W / 2, 370, 1000, lang, light=True)
        P.text(img, (W / 2, H - 52), url, "barlow-700.ttf", 34, "#0a3a80", "ms")
    else:                               # C: split, blue panel left, balls on white right
        img = P.gradient("#ffffff", "#eef3fb")
        dr = P.ImageDraw.Draw(img)
        left = P.gradient("#1f67c9", "#0a3a80").crop((0, 0, 430 * SS, H * SS))
        img.paste(left, (0, 0))
        P.brand(img, 52, 120, 44)
        P.text(img, (52, 230), g["label"].upper(), "barlow-condensed-800.ttf", 64, "#f6cd5c", "ls")
        P.text(img, (52, 286), w["latest"], "barlow-600.ttf", 30, "#f7f0dc", "ls")
        dt = day_text(d["date"], lang, game).split(" · ")
        P.text(img, (52, 330), dt[0], "barlow-500.ttf", 28, "#f7f0dc", "ls")
        P.text(img, (52, 368), dt[1], "barlow-500.ttf", 28, "#f7f0dc", "ls")
        P.text(img, (52, H - 56), url, "barlow-700.ttf", 28, "#fec207", "ls")
        P.balls(img, game, d, 430 + (W - 430) / 2, H / 2, W - 430 - 80, lang, light=True)
    return img.resize((W, H), P.Image.LANCZOS)


def latest_draws():
    draws = json.loads((ROOT / "draws.json").read_text(encoding="utf-8")).get("draws", [])
    out = {}
    for d in draws:
        if d.get("game") in GAMES and not d.get("nodraw") and d.get("nums") and isinstance(d.get("date"), str):
            if d["game"] not in out or d["date"] >= out[d["game"]]["date"]:
                out[d["game"]] = d
    return out


def painter():
    try:
        from PIL import Image, ImageDraw, ImageFont
    except ImportError:
        return None
    return Painter(Image, ImageDraw, ImageFont)


def build(variant="A"):
    """Writes og/<game>.jpg and og/<game>-es.jpg. Returns {game: draw date} for the pictures written."""
    P = painter()
    if P is None:
        print("Pillow not installed: link-preview pictures not rebuilt.")
        return {}
    out_dir = ROOT / "og"
    out_dir.mkdir(exist_ok=True)
    done = {}
    for game, d in latest_draws().items():
        try:                            # one odd result only skips that game's picture
            pics = [(game + ("-es" if lang == "es" else "") + ".jpg", render(P, game, d, lang, variant)) for lang in ("en", "es")]
        except Exception as e:
            print(f"{game}: picture not rebuilt ({e})")
            continue
        for name, img in pics:
            img.save(out_dir / name, "JPEG", quality=86, optimize=True, progressive=True)
        done[game] = d["date"]
    # the pages read this to point at each picture with ?v=<draw date> (so apps fetch the new one)
    vf = out_dir / "versions.json"
    try:
        old = json.loads(vf.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        old = {}
    old.update(done)
    vf.write_text(json.dumps(old, indent=1, sort_keys=True) + "\n", encoding="utf-8")
    return done


if __name__ == "__main__":
    if "--samples" in sys.argv:
        P = painter()
        dd = latest_draws()
        sd = ROOT / "og" / "samples"
        sd.mkdir(parents=True, exist_ok=True)
        for v in "ABC":
            for game in ("boledo", "fantasy5", "lottery"):
                render(P, game, dd[game], "en", v).save(sd / f"{v}-{game}.jpg", "JPEG", quality=88)
        print("samples in", sd)
    else:
        print(build())
