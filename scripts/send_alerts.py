"""Send draw alerts (web push) for new results in draws.json. Added 22 Nov 2026.

Runs at the end of both results jobs (BBN and Admin saves). It never changes draws.json and never
fails the job: any problem is printed and the job carries on.

Rules (agreed with the owner, 22 Nov 2026):
- One alert per draw, only to phones that picked that game. Draws that land close together
  (one run) go out as ONE alert.
- Each alert shows the winning number(s) plus one hook, in this order (23 Nov 2026):
  1. a Lucky Number that hit;
  2. news: the same number again soon (back-to-back, or 2nd time within 5 draws; Fantasy 5 needs
     3 repeats or 3 draws in a row; Pick 3 needs the whole number, or a digit 3 draws in a row),
     a number back after a long break (CAME_BACK), or a new longest-wait record (only once a game
     has RECORD_MIN_DRAWS of history);
  3. a Lucky Number still out;
  4. a plain fact, alternating: the longest wait, or how many numbers haven't played lately.
  Wording reports what happened; it never says a number is "due".
- No alerts 10:30 pm to 6:00 am Belize time: held and sent on the next run after 6:00 am.
- Old results (more than 14 hours after the draw) are never alerted (no late or catch-up spam).
- After 10 alerts in a row not opened, the phone gets one "paused" note and then only a
  weekly roundup (Sunday morning). Tapping any alert turns per-draw alerts back on.

Needs (GitHub secrets): VAPID_PRIVATE_KEY, PUSH_SENDER_TOKEN. Without them it does nothing.
The Supabase address and public key are read from supabase-config.js.
Test without sending: python scripts/send_alerts.py --dry-run [--now 2026-11-23T21:10]
"""
import datetime as dt
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request

DRAWS = "draws.json"
BELIZE = dt.timezone(dt.timedelta(hours=-6))
LABELS = {"boledo": "Boledo", "lottery": "Sunday Jackpot", "fantasy5": "Fantasy 5", "pick3": "Pick 3"}
AT = {"boledo": (21, 0), "pick3": (20, 30), "fantasy5": (20, 0), "lottery": (10, 0)}
BOARD = {"boledo": [f"{i:02d}" for i in range(100)], "lottery": [f"{i:02d}" for i in range(100)],
         "fantasy5": [f"{i:02d}" for i in range(1, 40)]}
SPOTS = ["1st", "2nd", "3rd"]
MAX_AGE_H = 14                  # don't alert results older than this (hours after the draw)
QUIET = ((22, 30), (6, 0))      # Belize time: hold alerts in this window
PAUSE_AFTER = 10                # alerts in a row not opened -> weekly roundup only
SEND_BUDGET_S = 80              # stop sending after this many seconds so push_done always runs (2-min step limit)
# Hook thresholds, tuned on the real results (23 Nov 2026) so each fires now and then, not every draw.
CAME_BACK = {"boledo": 30, "lottery": 20, "fantasy5": 20, "pick3": 25}   # "came back after N draws"
REPEAT_WINDOW = 5                 # Boledo / Sunday Jackpot / Pick 3 (whole number): "played again within 5 draws"
# "Longest wait in our results" only once a game has enough history for a record to mean something
# (about 3x the board), and only on the draw the record is broken.
RECORD_MIN_DRAWS = {"boledo": 300, "lottery": 300, "fantasy5": 120, "pick3": 60}
MISSING_WINDOW = {"boledo": 30, "lottery": 30, "fantasy5": 10, "pick3": 10}  # "N numbers haven't played in the last W draws"
SUBJECT = "mailto:contact@missingnumbers.bz"


# ---------- the numbers (same counting as the site: app.js GAMES[...].keys and renderMine) ----------
def keys(d):
    g, n = d["game"], d["nums"]
    if g == "boledo":
        return [f"{int(n[0]):02d}"]
    if g == "lottery":
        return [f"{int(n[0]):04d}"[-2:]]
    if g == "fantasy5":
        return [f"{int(x):02d}" for x in n]
    return [f"{i}:{x}" for i, x in enumerate(n[:3])]          # pick3: spot:digit


SPOT = {1: "2nd", 2: "3rd"}


def side_keys(d):
    """Sunday Jackpot only: (prize index, last two digits) of the 2nd and 3rd prizes. Starred and alerted, never counted."""
    if d["game"] != "lottery":
        return []
    return [(i, f"{int(x):04d}"[-2:]) for i, x in enumerate(d["nums"]) if i in (1, 2) and str(x).strip().isdigit()]


def shown(d):
    g, n = d["game"], d["nums"]
    if g == "boledo":
        return f"{int(n[0]):02d}"
    if g == "lottery":
        return " · ".join(f"{int(x):04d}" for x in n)
    if g == "fantasy5":
        o = d.get("order")                                  # BBN's draw order when known (owner, Dec 6, 2026)
        if isinstance(o, list) and sorted(f"{int(x):02d}" for x in o) == sorted(f"{int(x):02d}" for x in n):
            n = o
        return " ".join(f"{int(x):02d}" for x in n) + (f" · {d['letter']}" if d.get("letter") else "")
    return "-".join(str(x) for x in n)


def label(g, key):
    """How a number reads in an alert: '18', or '7 in the 1st spot' for Pick 3."""
    if g == "pick3":
        i, dg = key.split(":")
        return f"{dg} in the {SPOTS[int(i)]} spot"
    return key


def history(all_draws, g):
    return sorted((d for d in all_draws if d["game"] == g and not d.get("nodraw") and d.get("nums")),
                  key=lambda d: d["date"])


def draws_out(seq, key, upto=None):
    """Draws since `key` last played, counting the draws in seq[:upto]. None = never in our results."""
    seq = seq[:upto] if upto is not None else seq
    for i in range(len(seq) - 1, -1, -1):
        if key in keys(seq[i]):
            return len(seq) - 1 - i
    return None


def board(g):
    return [f"{i}:{x}" for i in range(3) for x in "0123456789"] if g == "pick3" else BOARD[g]


def longest_out(seq, g):
    best = None
    for k in board(g):
        o = draws_out(seq, k)
        o = len(seq) if o is None else o
        if best is None or o > best[1]:
            best = (k, o)
    return best


def plural(n):
    return f"{n} draw" + ("" if n == 1 else "s")


# ---------- building one alert ----------
def and_list(items):
    return items[0] if len(items) == 1 else ", ".join(items[:-1]) + " and " + items[-1]


def repeat_hook(g, seq, ks):
    """Same number again within a short time. Stricter for Fantasy 5 and Pick 3, where small repeats are common."""
    cur, prev = seq[-1], seq[:-1]
    if not prev:
        return None
    last = set(keys(prev[-1]))
    if g in ("boledo", "lottery"):
        k = ks[0]
        for back, d in enumerate(reversed(prev[-REPEAT_WINDOW:]), start=1):
            if k in keys(d):
                if back == 1:
                    return f"{k} played again! Back-to-back draws →"
                return f"{k} played again, its 2nd time in {back + 1} draws →"
        return None
    if g == "fantasy5":
        three = [k for k in ks if len(prev) >= 2 and k in last and k in keys(prev[-2])]
        if three:
            return f"{three[0]} played 3 draws in a row! →"
        again = [k for k in ks if k in last]
        if len(again) >= 3:
            return f"{and_list(again)} played again, back-to-back draws →"
        return None
    # pick3: the whole number again, or a digit in the same spot 3 draws in a row
    for back, d in enumerate(reversed(prev[-REPEAT_WINDOW:]), start=1):
        if keys(d) == ks:
            when = "back-to-back draws" if back == 1 else f"its 2nd time in {back + 1} draws"
            return f"{shown(cur)} again! Same number, {when} →"
    three = [k for k in ks if len(prev) >= 2 and k in last and k in keys(prev[-2])]
    if three:
        return f"{label(g, three[0])}, 3 draws in a row! →"
    return None


def comeback_hook(g, seq, ks):
    back = [(k, draws_out(seq, k, len(seq) - 1)) for k in ks]
    back = sorted(((k, o) for k, o in back if o is not None and o >= CAME_BACK[g]), key=lambda x: -x[1])
    if not back:
        return None
    if len(back) == 1:
        k, o = back[0]
        return f"{label(g, k)} came back after {plural(o)}! See what's still missing →"
    parts = [f"{label(g, k)} ({o} draws)" for k, o in back]
    return f"{len(back)} numbers came back after long breaks: {and_list(parts)} →"


def record_hook(g, seq):
    """A number has just been out longer than any number ever was in our results."""
    if len(seq) < RECORD_MIN_DRAWS[g]:
        return None
    best = 0
    for k in board(g):
        pos = [i for i, d in enumerate(seq[:-1]) if k in keys(d)]
        best = max([best] + [b - a - 1 for a, b in zip(pos, pos[1:])])
    for k in board(g):
        seen = any(k in keys(d) for d in seq[:-1])
        if seen and draws_out(seq, k) == best + 1:
            return f"{label(g, k)} is now out {best + 1} draws, the longest wait in all our {LABELS[g]} results →"
    return None


def fallback_hook(g, seq):
    """No news this draw: alternate between two plain facts so alerts don't repeat word for word."""
    if len(seq) % 2 == 0:
        k, o = longest_out(seq, g)
        more = "+" if draws_out(seq, k) is None else ""
        return f"{label(g, k)} hasn't played in {o}{more} draws, the longest wait →"
    if g == "pick3":
        picks = []
        for i in range(3):
            k, o = max(((f"{i}:{x}", draws_out(seq, f"{i}:{x}")) for x in "0123456789"),
                       key=lambda t: len(seq) if t[1] is None else t[1])
            picks.append(k.split(":")[1])
        return f"Longest out by spot: {picks[0]} (1st), {picks[1]} (2nd), {picks[2]} (3rd). See them all →"
    w = min(MISSING_WINDOW[g], len(seq))
    seen = {k for d in seq[-w:] for k in keys(d)}
    n = len([k for k in board(g) if k not in seen])
    return f"{n} numbers haven't played in the last {w} draws. See which →"


def hook_for(d, seq, mine):
    """One line that makes the tap worth it: your numbers first, then real news, then a plain fact."""
    g = d["game"]
    idx = next(i for i, x in enumerate(seq) if x["id"] == d["id"])
    seq = seq[:idx + 1]                       # only what was known when this draw came in
    ks = keys(d)
    hit = [k for k in ks if k in mine]
    if hit:
        # Pick 3: every spot matches = the straight win; otherwise name every match, not just the first (owner, Dec 3, 2026)
        if g == "pick3" and len(hit) == 3:
            return "hit", f"All 3 spots match your Lucky Numbers: {shown(d)}! 🎉"
        if len(hit) == 1:
            return "hit", f"Your Lucky Number {label(g, hit[0])} played! 🎉"
        return "hit", f"Your Lucky Numbers {and_list([label(g, k) for k in hit])} played! 🎉"
    # Sunday Jackpot: the last two digits of the 2nd/3rd prize are not counted, but members want to know (owner, Dec 3, 2026)
    side = [(i, k) for i, k in side_keys(d) if k in mine]
    if side:
        i, k = side[0]
        return "side", f"Your Lucky Number {k} came up in the {SPOT[i]} prize ⭐"
    for kind, line in (("repeat", repeat_hook(g, seq, ks)), ("back", comeback_hook(g, seq, ks)), ("record", record_hook(g, seq))):
        if line:
            return kind, line
    if mine:
        outs = [(k, draws_out(seq, k)) for k in mine]
        outs = [(k, len(seq) if o is None else o, "+" if o is None else "") for k, o in outs]
        k, o, more = max(outs, key=lambda x: x[1])
        if o >= 3:
            return "mine", f"Your {label(g, k)} is still out: {o}{more} draws →"
    return "out", fallback_hook(g, seq)


RANK = {"hit": 0, "side": 1, "repeat": 2, "back": 2, "record": 2, "mine": 3, "out": 4}


def message(new, histories, sub):
    games = [g for g in sub["games"]]
    mine = sub.get("mine") or {}
    mine_draws = [d for d in new if d["game"] in games]
    if not mine_draws:
        return None
    # personal hits first, then the order the draws happened
    scored = []
    for d in mine_draws:
        kind, line = hook_for(d, histories[d["game"]], [str(x) for x in mine.get(d["game"], [])])
        scored.append((RANK[kind], d, kind, line))
    scored.sort(key=lambda x: (x[0], x[1]["date"], AT[x[1]["game"]]))
    top = scored[0]
    d = top[1]
    if len(mine_draws) == 1:
        title = f"WEHPLAY? {LABELS[d['game']]}: {shown(d)}"   # owner, Nov 23, 2026; all caps "WEHPLAY?" Dec 4, 2026
        if top[2] == "hit":
            title += " · your numbers hit!" if top[3].startswith(("All 3", "Your Lucky Numbers")) else " · your number hit!"
        elif top[2] == "side":
            title += " · your number came up"
        body = top[3]
    else:
        title = "WEHPLAY? Results are in"
        if top[2] == "hit":
            title = "WEHPLAY? Results are in · your number hit!"
        elif top[2] == "side":
            title = "WEHPLAY? Results are in · your number came up"
        body = "\n".join(f"{LABELS[x['game']]}: {shown(x)}" for _, x, _, _ in sorted(scored, key=lambda s: AT[s[1]["game"]])) + "\n" + top[3]
    return {"title": title, "body": body, "url": f"/?game={d['game']}&alert=1", "tag": "mn-draw"}


def paused_message():
    return {"title": "Draw alerts paused",
            "body": "We'll send a weekly roundup on Sundays instead. Tap here to get an alert after every draw again.",
            "url": "/?alert=1", "tag": "mn-paused"}


def weekly_message(histories, sub):
    parts = []
    for g in [g for g in LABELS if g in sub["games"]]:
        seq = histories[g]
        if not seq:
            continue
        k, o = longest_out(seq, g)
        more = "+" if draws_out(seq, k) is None else ""
        parts.append(f"{LABELS[g]} {label(g, k)} ({o}{more})")
    if not parts:
        return None
    return {"title": "This week's missing numbers",
            "body": "Longest out: " + " · ".join(parts) + ". Tap to turn draw alerts back on.",
            "url": "/?alert=1", "tag": "mn-weekly"}


# ---------- timing ----------
def draw_time(d):
    y, m, dd = map(int, d["date"].split("-"))
    h, mi = AT[d["game"]]
    return dt.datetime(y, m, dd, h, mi, tzinfo=BELIZE)


def quiet(now):
    t = (now.hour, now.minute)
    return t >= QUIET[0] or t < QUIET[1]


# ---------- Supabase + sending ----------
def supabase_cfg():
    txt = open("supabase-config.js", encoding="utf-8").read()
    url = re.search(r"url:\s*'([^']+)'", txt).group(1).rstrip("/")
    key = re.search(r"key:\s*'([^']+)'", txt).group(1)
    return url, key


def rpc(fn, body):
    url, key = supabase_cfg()
    req = urllib.request.Request(f"{url}/rest/v1/rpc/{fn}", data=json.dumps(body).encode(), method="POST",
                                 headers={"Content-Type": "application/json", "apikey": key, "Authorization": f"Bearer {key}"})
    with urllib.request.urlopen(req, timeout=20) as r:
        raw = r.read()
    return json.loads(raw) if raw else None


def send(sub, payload, private_key):
    """Returns 'sent', 'gone' (phone unsubscribed; forget it), 'rejected' (the push service refused this
    sign-up, e.g. made-up keys: counted, and removed after a few in a row) or 'error' (network trouble, busy service)."""
    from pywebpush import webpush, WebPushException
    info = {"endpoint": sub["endpoint"], "keys": {"p256dh": sub["p256dh"], "auth": sub["auth"]}}
    try:
        webpush(info, json.dumps(payload), vapid_private_key=private_key, vapid_claims={"sub": SUBJECT},
                ttl=6 * 3600, headers={"Urgency": "high"}, timeout=15)
        return "sent"
    except WebPushException as e:
        code = getattr(e.response, "status_code", None)
        if code in (404, 410):
            return "gone"
        print(f"  push failed ({code}): {str(e)[:160]}")
        return "rejected" if isinstance(code, int) and 400 <= code < 500 and code != 429 else "error"
    except Exception as e:                                  # network trouble etc.
        print(f"  push failed: {str(e)[:160]}")
        return "error"


def clean(v):
    """Secrets pasted or piped on Windows can pick up a byte-order mark, quotes or line breaks."""
    return v.replace("﻿", "").strip().strip('"').strip("'").strip()


def describe(v):
    """Safe to print: length, character types and the start of the SHA-256 hash; never the value."""
    import hashlib
    kinds = "".join(sorted({"a" if c.isalnum() else "-" if c in "-_" else "?" for c in v}))
    return f"length {len(v)}, chars [{kinds}], sha256 {hashlib.sha256(v.encode()).hexdigest()[:8]}"


def check_secrets(token, private_key):
    """Explain a bad secret in the log instead of a bare 'HTTP Error 400'."""
    ok = True
    try:
        rpc("push_due", {"p_token": token, "p_ids": []})
    except urllib.error.HTTPError as e:
        body = e.read().decode(errors="replace")[:200]
        print(f"Draw alerts: PUSH_SENDER_TOKEN was refused ({e.code} {body}). Token seen: {describe(token)}")
        ok = False
    try:
        from py_vapid import Vapid
        Vapid.from_string(private_key)
    except Exception as e:
        print(f"Draw alerts: VAPID_PRIVATE_KEY can't be read ({type(e).__name__}). Key seen: {describe(private_key)}")
        ok = False
    return ok


# ---------- Spanish alerts (4 Dec 2026) ----------
# Phones signed up on the /es/ pages get the same alert in Spanish (wording follows data/glossary-es.md:
# game names stay in English, jugó, sorteo, tú). English alerts are built first and never change; this only rewrites the text.
ES_RULES = [
    # numbers inside sentences (game names stay in English: owner rule 4 Dec 2026)
    (r"(\d) in the 1st spot", r"\1 en la 1ra posición"),
    (r"(\d) in the 2nd spot", r"\1 en la 2da posición"),
    (r"(\d) in the 3rd spot", r"\1 en la 3ra posición"),
    # titles
    (r" · your numbers hit!$", " · ¡tus números jugaron!"),
    (r" · your number hit!$", " · ¡tu número jugó!"),
    (r" · your number came up$", " · salió tu número"),
    (r"^WEHPLAY\? Results are in", "WEHPLAY? Ya salieron los resultados"),
    (r"^Draw alerts paused$", "Avisos de sorteo en pausa"),
    (r"^We'll send a weekly roundup on Sundays instead\. Tap here to get an alert after every draw again\.$",
     "Ahora te mandamos un resumen semanal los domingos. Toca aquí para volver a recibir un aviso después de cada sorteo."),
    (r"^This week's missing numbers$", "Los números que faltan esta semana"),
    (r"^Longest out: (.*)\. Tap to turn draw alerts back on\.$", r"Más tiempo sin jugar: \1. Toca para volver a activar los avisos de sorteo."),
    # your Lucky Numbers
    (r"^All 3 spots match your Lucky Numbers: (.*)! 🎉$", r"¡Las 3 posiciones coinciden con tus números de la suerte: \1! 🎉"),
    (r"^Your Lucky Number (.*) played! 🎉$", r"¡Tu número de la suerte \1 jugó! 🎉"),
    (r"^Your Lucky Numbers (.*) played! 🎉$", r"¡Tus números de la suerte \1 jugaron! 🎉"),
    (r"^Your Lucky Number (.*) came up in the 2nd prize ⭐$", r"Tu número de la suerte \1 salió en el 2do premio ⭐"),
    (r"^Your Lucky Number (.*) came up in the 3rd prize ⭐$", r"Tu número de la suerte \1 salió en el 3er premio ⭐"),
    (r"^Your (.*) is still out: (\d+\+?) draws →$", r"Tu \1 sigue sin jugar: \2 sorteos →"),
    # news
    (r"^(.*) played again! Back-to-back draws →$", r"¡\1 jugó otra vez! Dos sorteos seguidos →"),
    (r"^(.*) played again, its 2nd time in (\d+) draws →$", r"\1 jugó otra vez, su 2da vez en \2 sorteos →"),
    (r"^(.*) played 3 draws in a row! →$", r"¡\1 jugó 3 sorteos seguidos! →"),
    (r"^(.*) played again, back-to-back draws →$", r"\1 jugaron otra vez, dos sorteos seguidos →"),
    (r"^(.*) again! Same number, back-to-back draws →$", r"¡\1 otra vez! El mismo número, dos sorteos seguidos →"),
    (r"^(.*) again! Same number, its 2nd time in (\d+) draws →$", r"¡\1 otra vez! El mismo número, su 2da vez en \2 sorteos →"),
    (r"^(.*), 3 draws in a row! →$", r"\1, ¡3 sorteos seguidos! →"),
    (r"^(.*) came back after 1 draw! See what's still missing →$", r"¡\1 volvió después de 1 sorteo! Mira lo que todavía falta →"),
    (r"^(.*) came back after (\d+) draws! See what's still missing →$", r"¡\1 volvió después de \2 sorteos! Mira lo que todavía falta →"),
    (r"^(\d+) numbers came back after long breaks: (.*) →$", r"\1 números volvieron después de mucho tiempo: \2 →"),
    (r"^(.*) is now out (\d+) draws, the longest wait in all our (.*) results →$",
     r"\1 lleva \2 sorteos sin jugar, la espera más larga en todos nuestros resultados del \3 →"),
    (r"^(.*) hasn't played in (\d+\+?) draws, the longest wait →$", r"\1 no ha jugado en \2 sorteos, la espera más larga →"),
    (r"^Longest out by spot: (\d) \(1st\), (\d) \(2nd\), (\d) \(3rd\)\. See them all →$",
     r"Más tiempo sin jugar por posición: \1 (1ra), \2 (2da), \3 (3ra). Míralos todos →"),
    (r"^(\d+) numbers haven't played in the last (\d+) draws\. See which →$", r"\1 números no han jugado en los últimos \2 sorteos. Mira cuáles →"),
    # small pieces left inside the lines above
    (r"\((\d+) draws\)", r"(\1 sorteos)"),
    (r" and (?=\S)", " y "),
]


def es_line(line):
    for pat, rep_ in ES_RULES:
        line = re.sub(pat, rep_, line)
    return line


def to_spanish(payload):
    """The same alert in Spanish, opening the Spanish page."""
    out = dict(payload)
    for k in ("title", "body"):
        out[k] = "\n".join(es_line(x) for x in payload[k].split("\n"))
    if out["url"].startswith("/?"):
        out["url"] = "/es" + out["url"]
    return out


def tidy_sub(s):
    """Clean one sign-up row before use (added 27 Nov 2026, security review).
    Anyone can save a sign-up with the public key, so a row may hold odd data on purpose.
    Returns a safe copy, or None to skip the row. One bad row must never stop alerts for everyone."""
    if not isinstance(s, dict) or not all(isinstance(s.get(k), str) and s.get(k) for k in ("endpoint", "p256dh", "auth")):
        return None
    games = [g for g in (s.get("games") or []) if isinstance(g, str) and g in LABELS] if isinstance(s.get("games"), list) else []
    if not games:
        return None
    raw = s.get("mine") if isinstance(s.get("mine"), dict) else {}
    mine = {}
    for g in games:
        v = raw.get(g)
        if isinstance(v, list):
            nums = [str(x) for x in v if isinstance(x, (str, int)) and not isinstance(x, bool) and re.fullmatch(r"\d{1,4}|[0-2]:\d", str(x))][:12]  # Pick 3 = "spot:digit"
            if nums:
                mine[g] = nums
    unopened = s.get("unopened")
    return {"endpoint": s["endpoint"], "p256dh": s["p256dh"], "auth": s["auth"], "games": games, "mine": mine,
            "mode": "weekly" if s.get("mode") == "weekly" else "each",
            "unopened": unopened if isinstance(unopened, int) and not isinstance(unopened, bool) else 0,
            "lang": "es" if s.get("lang") == "es" else "en"}


# ---------- confirming new sign-ups (security scan follow-up, 6 Dec 2026) ----------
# .github/workflows/confirm-alerts.yml runs this every 10 minutes. Each new sign-up gets one "alerts are on"
# notification. Accepted = a real phone, confirmed. Refused = made up, deleted at once (supabase/signup-and-alert-confirm-2026-12-06.sql).
def welcome_message(lang):
    if lang == "es":
        return {"title": "Avisos de WEHPLAY? activados ✓",
                "body": "Te avisaremos después de cada sorteo de tus juegos.", "url": "/es/", "tag": "mn-welcome"}
    return {"title": "WEHPLAY? alerts are on ✓",
            "body": "We'll let you know after each draw of your games.", "url": "/", "tag": "mn-welcome"}


def confirm_main():
    token, private_key = clean(os.environ.get("PUSH_SENDER_TOKEN", "")), clean(os.environ.get("VAPID_PRIVATE_KEY", ""))
    if not token:
        print("Alert check: secrets not set, nothing to do.")
        return
    pending = rpc("push_pending", {"p_token": token}) or []
    if "--count" in sys.argv:                       # first step of the job: no extra tools needed to just count
        print(f"Alert check: {len(pending)} new sign-up(s) waiting.")
        out = os.environ.get("GITHUB_OUTPUT")
        if out:
            with open(out, "a", encoding="utf-8") as f:
                f.write(f"pending={len(pending)}\n")
        return
    if not private_key:
        print("Alert check: VAPID_PRIVATE_KEY not set, nothing sent.")
        return
    ok, refused, later = [], [], 0
    deadline = time.monotonic() + SEND_BUDGET_S
    for s in pending:
        if time.monotonic() > deadline:
            print("Alert check: time budget used, saving progress")
            break
        if not (isinstance(s, dict) and all(isinstance(s.get(k), str) and s.get(k) for k in ("endpoint", "p256dh", "auth"))):
            continue
        r = send(s, welcome_message(s.get("lang")), private_key)
        if r == "sent":
            ok.append(s["endpoint"])
        elif r in ("gone", "rejected"):
            refused.append(s["endpoint"])
        else:
            later += 1                              # network trouble: try again next run
    print(f"Alert check: {len(ok)} confirmed, {len(refused)} refused and removed, {later} to retry.")
    if ok or refused:
        rpc("push_confirmed", {"p_token": token, "p_ok": ok, "p_refused": refused})


def main():
    if "--confirm" in sys.argv:
        confirm_main()
        return
    dry = "--dry-run" in sys.argv
    now = dt.datetime.now(BELIZE)
    if "--now" in sys.argv:
        now = dt.datetime.fromisoformat(sys.argv[sys.argv.index("--now") + 1]).replace(tzinfo=BELIZE)
    token, private_key = clean(os.environ.get("PUSH_SENDER_TOKEN", "")), clean(os.environ.get("VAPID_PRIVATE_KEY", ""))
    if not dry and not (token and private_key):
        print("Draw alerts: secrets not set, nothing sent.")
        return

    if not dry and not check_secrets(token, private_key):
        return

    data = json.load(open(DRAWS, encoding="utf-8"))
    all_draws = data.get("draws", [])
    histories = {g: history(all_draws, g) for g in LABELS}
    since = (now - dt.timedelta(days=2)).date().isoformat()
    recent = [d for d in all_draws if d["date"] >= since and d.get("game") in LABELS and not d.get("nodraw") and d.get("nums")]
    weekly_id = f"weekly-{now.date().isoformat()}"
    weekly_due = now.weekday() == 6 and (6, 0) <= (now.hour, now.minute) < (12, 0)
    ids = [d["id"] for d in recent] + ([weekly_id] if weekly_due else [])

    if dry:
        subs, done = json.loads(os.environ.get("DRY_SUBS", "[]")), set()
    else:
        due = rpc("push_due", {"p_token": token, "p_ids": ids})
        subs, done = due["subs"], set(due["done"])
    clean_subs = [t for t in (tidy_sub(x) for x in (subs or [])) if t]
    if len(clean_subs) != len(subs or []):
        print(f"Draw alerts: skipped {len(subs or []) - len(clean_subs)} sign-up(s) with unreadable data.")
    subs = clean_subs

    new = [d for d in recent if d["id"] not in done]
    stale = [d for d in new if (now - draw_time(d)).total_seconds() > MAX_AGE_H * 3600]
    fresh = [d for d in new if d not in stale and now >= draw_time(d)]
    handled = [d["id"] for d in stale]
    if stale:
        print("Too old to alert (marked done): " + ", ".join(d["id"] for d in stale))
    if fresh and quiet(now):
        print("Quiet hours: holding " + ", ".join(d["id"] for d in fresh))
        fresh = []

    sent, gone, paused, failed, weekly_sent = [], [], [], [], []
    # time budget (security review 3 Dec 2026): the workflow step stops after 2 minutes, so stop sending
    # in time for push_done to save what was sent; otherwise one slow list would stall every later run
    deadline = time.monotonic() + SEND_BUDGET_S
    out_of_time = lambda: time.monotonic() > deadline
    if fresh:
        handled += [d["id"] for d in fresh]
        for s in subs:
            if out_of_time():
                print("Draw alerts: time budget used, saving progress")
                break
            if s.get("mode") == "weekly":
                continue
            if s.get("unopened", 0) >= PAUSE_AFTER:
                if not any(d["game"] in s["games"] for d in fresh):
                    continue
                payload, is_pause = paused_message(), True
            else:
                try:
                    payload, is_pause = message(fresh, histories, s), False
                except Exception as e:                      # one odd row never stops the rest
                    print(f"  skipped one phone: {type(e).__name__}")
                    continue
            if not payload:
                continue
            if s.get("lang") == "es":
                payload = to_spanish(payload)
            if dry:                                         # never print a phone's alert in real runs: the
                print(f"[dry run] -> {payload['title']} | {payload['body']}")   # Actions log is public (scan 6 Dec 2026)
            r = "sent" if dry else send(s, payload, private_key)
            if r == "gone":
                gone.append(s["endpoint"])
            elif r == "rejected":
                failed.append(s["endpoint"])
            elif r == "sent":
                (paused if is_pause else sent).append(s["endpoint"])
    if weekly_due and weekly_id not in done and not quiet(now):
        handled.append(weekly_id)
        for s in subs:
            if out_of_time():
                print("Draw alerts: time budget used, saving progress")
                break
            if s.get("mode") != "weekly":
                continue
            try:
                payload = weekly_message(histories, s)
            except Exception as e:                          # one odd row never stops the rest
                print(f"  skipped one phone: {type(e).__name__}")
                continue
            if not payload:
                continue
            if s.get("lang") == "es":
                payload = to_spanish(payload)
            if dry:
                print(f"[dry run] -> {payload['title']} | {payload['body']}")
            r = "sent" if dry else send(s, payload, private_key)
            if r == "gone":
                gone.append(s["endpoint"])
            elif r == "rejected":
                failed.append(s["endpoint"])
            elif r == "sent":
                weekly_sent.append(s["endpoint"])

    print(f"Draw alerts: {len(fresh)} new draw(s), {len(sent)} sent, {len(paused)} paused, {len(weekly_sent)} weekly, "
          f"{len(failed)} refused, {len(gone)} removed, {len(subs)} phone(s) signed up.")
    if not dry and handled:
        body = {"p_token": token, "p_ids": handled, "p_sent": sent, "p_gone": gone, "p_paused": paused}
        # refused and delivered weekly phones (security scan 6 Dec 2026): the database removes sign-ups the push
        # services keep refusing, and puts phones that were ever delivered to first in line.
        # Needs supabase/security-fixes-2026-12-06.sql; without it, save the old way so alerts never stop.
        try:
            rpc("push_done", {**body, "p_failed": failed, "p_ok": weekly_sent})
        except urllib.error.HTTPError as e:
            print(f"Draw alerts: new push_done refused ({e.code}), saving the old way")
            rpc("push_done", body)


if __name__ == "__main__":
    try:
        main()
    except Exception as e:                                  # never break the results job
        print(f"Draw alerts: skipped because of an error: {e}")
