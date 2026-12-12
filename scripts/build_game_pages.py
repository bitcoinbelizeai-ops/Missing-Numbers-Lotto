"""Build the four game pages (/boledo/, /fantasy-5/, /pick-3/, /sunday-jackpot/) from index.html.

Each page is the same app as the home page, opened on one game, with its own Google title,
description, address (canonical), a game heading, a short "About" panel and the latest result
written into the page. app.js refreshes that latest-result line when the page opens.

Run it after any change to index.html (and whenever you like to refresh the latest results):
    python scripts/build_game_pages.py
"""
import datetime
import hashlib
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SITE = "https://missingnumbers.bz"

# draw days and times: keep in step with SCHEDULE in app.js
GAMES = {
    "boledo": {
        "slug": "boledo",
        "label": "Boledo",
        "h1": "Belize Boledo Results",
        "when": "Drawn Monday to Friday at 9:00 pm, Belize time",
        "title": "Belize Boledo Results: Today's Winning Number | Missing Numbers",
        "desc": "Latest Belize Boledo result, drawn Monday to Friday at 9:00 pm. See the winning number "
                "within minutes of the draw, past results and which numbers haven't played lately.",
        "about": [
            "Boledo is drawn Monday to Friday at 9:00 pm, Belize time. There is normally no draw on public holidays.",
            "This page shows each winning number within minutes of the draw, the past results, and which numbers "
            "from 00 to 99 haven't played lately.",
        ],
    },
    "fantasy5": {
        "slug": "fantasy-5",
        "label": "Fantasy 5",
        "h1": "Fantasy 5 Belize Results",
        "when": "Drawn Tuesday, Thursday and Saturday at 8:00 pm, Belize time",
        "title": "Fantasy 5 Belize Results: Latest Winning Numbers | Missing Numbers",
        "desc": "Latest Fantasy 5 Belize numbers, drawn Tuesday, Thursday and Saturday at 8:00 pm. See the five "
                "winning numbers and letter, past results and which numbers haven't played lately.",
        "about": [
            "Fantasy 5 is drawn Tuesday, Thursday and Saturday at 8:00 pm, Belize time. Five numbers from 1 to 39 "
            "are drawn, plus a letter.",
            "This page shows the winning numbers within minutes of the draw, the next jackpot when it is announced, "
            "the past results, and which numbers haven't played lately.",
        ],
    },
    "pick3": {
        "slug": "pick-3",
        "label": "Pick 3",
        "h1": "Pick 3 Belize Results",
        "when": "Drawn Monday to Friday at 8:30 pm, Belize time",
        "title": "Pick 3 Belize Results: Today's Winning Numbers | Missing Numbers",
        "desc": "Latest Pick 3 Belize result, drawn Monday to Friday at 8:30 pm. See the three winning digits "
                "within minutes of the draw, past results and which digits haven't played lately.",
        "about": [
            "Pick 3 is drawn Monday to Friday at 8:30 pm, Belize time. Three digits from 0 to 9 are drawn, in order. "
            "There is normally no draw on public holidays.",
            "This page shows the winning digits within minutes of the draw, the past results, and which digits "
            "haven't played lately in each position.",
        ],
    },
    "lottery": {
        "slug": "sunday-jackpot",
        "label": "Sunday Jackpot",
        "h1": "Belize Sunday Jackpot Results",
        "when": "Drawn Sunday at 10:00 am, Belize time",
        "title": "Belize Sunday Jackpot Results: Latest Prize Numbers | Missing Numbers",
        "desc": "Latest Belize Sunday Jackpot result, drawn Sunday at 10:00 am. See the 1st, 2nd and 3rd prize "
                "numbers, past results and which 2-digit endings haven't played lately.",
        "about": [
            "The Sunday Jackpot is drawn on Sunday at 10:00 am, Belize time. If a Sunday draw is postponed, it can "
            "be held on Monday instead.",
            "This page shows the 1st, 2nd and 3rd prize numbers, the past results, and which 2-digit endings of the "
            "1st prize haven't played lately.",
        ],
    },
}
ORDER = ["boledo", "fantasy5", "pick3", "lottery"]

DAYS = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
MONTHS = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
          "October", "November", "December"]


def esc(s):
    return (str(s).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;"))


def shown_nums(d):
    """Fantasy 5 in BBN's draw order when known (same as shownNums() in app.js); nums stay sorted."""
    n = [str(x) for x in d["nums"]]
    o = d.get("order")
    if d.get("game") == "fantasy5" and isinstance(o, list) and len(o) == len(n):
        a = [str(x).zfill(2) for x in o]
        if sorted(a) == sorted(x.zfill(2) for x in n):
            return a
    return n


def latest_sentence(d):
    """Same wording as latestSentence() in app.js."""
    t = datetime.date.fromisoformat(d["date"])
    day = f"{DAYS[t.weekday()]} {t.day} {MONTHS[t.month - 1]} {t.year}"
    n = shown_nums(d)
    g = d["game"]
    if g == "boledo":
        val = n[0].zfill(2)
    elif g == "pick3":
        val = "-".join(n)
    elif g == "fantasy5":
        val = " ".join(x.zfill(2) for x in n) + (f", letter {d['letter']}" if d.get("letter") else "")
    else:
        val = "1st prize " + n[0].zfill(4)
        if len(n) > 1:
            val += ", 2nd " + n[1].zfill(4)
        if len(n) > 2:
            val += ", 3rd " + n[2].zfill(4)
    return f"Latest result: <b>{esc(val)}</b>, drawn {day}."


def latest_draw(draws, game):
    ok = [d for d in draws if d.get("game") == game and not d.get("nodraw") and d.get("nums")]
    return max(ok, key=lambda d: d["date"]) if ok else None


def sub_once(pattern, repl, text, what):
    new, n = re.subn(pattern, repl, text, count=1, flags=re.S)
    if n != 1:
        sys.exit(f"build_game_pages: could not find {what} in index.html")
    return new


# the game heading goes under the EN | ES pill when the page has one
HEADER_END = r'(</header>(?:\s*<nav class="lang-b".*?</nav>)?)'
ALT_RE = r'<link rel="alternate" hreflang="en" href="[^"]*">\s*<link rel="alternate" hreflang="es" href="[^"]*">\s*<link rel="alternate" hreflang="x-default" href="[^"]*">'


def set_alternates(page, path):
    """Google language tags: this page in English and Spanish (path like /boledo/ or /)."""
    tags = "\n".join([f'<link rel="alternate" hreflang="en" href="{SITE}{path}">',
                      f'<link rel="alternate" hreflang="es" href="{SITE}/es{path}">',
                      f'<link rel="alternate" hreflang="x-default" href="{SITE}{path}">'])
    new, n = re.subn(ALT_RE, lambda m: tags, page, count=1)
    return new


def og_picture(page, game, lang):
    """Point og:image at the latest-result picture made by build_share_images.py, if it exists."""
    try:
        ver = json.loads((ROOT / "og" / "versions.json").read_text(encoding="utf-8")).get(game)
    except (OSError, ValueError):
        ver = None
    name = game + ("-es" if lang == "es" else "") + ".jpg"
    # only a plain date goes into the page (versions.json is our own file, but never trust it blindly)
    if not isinstance(ver, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", ver) or not (ROOT / "og" / name).exists():
        return page
    label = GAMES[game]["label"]
    alt = (f"Último resultado de {label}, Belice" if lang == "es" else f"Latest {label} result, Belize lottery")
    page = sub_once(r'<meta property="og:image" content="[^"]*">',
                    f'<meta property="og:image" content="{SITE}/og/{name}?v={ver}">', page, "og:image")
    page = sub_once(r'<meta property="og:image:alt" content="[^"]*">',
                    f'<meta property="og:image:alt" content="{esc(alt)}">', page, "og:image:alt")
    return page


# Links like "terms.html" or "icons/icon-192.png" work in browsers thanks to <base href="/">, but some
# link-preview apps and crawlers ignore <base> and asked for /es/boledo/es/terms.html (404). Built pages
# therefore start every local link with "/" (12 Dec 2026). Script-made links still use <base>.
LOCAL_LINK = re.compile(r'(\s(?:src|href)=")(?![/#]|[a-z][a-z0-9+.-]*:)([^"]+")', re.I)


def absolute_links(page):
    return LOCAL_LINK.sub(r"\1/\2", page)


def update_sitemap(draws):
    """Set each results page's <lastmod> to its game's latest draw (home pages: newest of all games)."""
    path = ROOT / "sitemap.xml"
    xml = path.read_text(encoding="utf-8")
    days = {g: (latest_draw(draws, g) or {}).get("date") for g in ORDER}
    newest = max((d for d in days.values() if d), default=None)
    wanted = {"/": newest, "/es/": newest}
    for g in ORDER:
        wanted[f"/{GAMES[g]['slug']}/"] = wanted[f"/es/{GAMES[g]['slug']}/"] = days[g]

    def fix(m):
        loc, rest = m.group(1), m.group(2)
        day = wanted.get(loc[len(SITE):])
        if not day or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", day):
            return m.group(0)
        rest = re.sub(r"<lastmod>[^<]*</lastmod>", "", rest)
        return f"<url><loc>{loc}</loc><lastmod>{day}</lastmod>{rest}</url>"
    write_if_changed(path, re.sub(r"<url><loc>([^<]+)</loc>(.*?)</url>", fix, xml))


def build(home, game, draws):
    G = GAMES[game]
    url = f"{SITE}/{G['slug']}/"
    page = home
    page = sub_once(r'<html lang="en">', f'<html lang="en" data-page-game="{game}">', page, "<html>")
    page = sub_once(r'<meta charset="utf-8">',
                    '<meta charset="utf-8">\n<!-- Built by scripts/build_game_pages.py from index.html. '
                    'Do not edit by hand: change index.html, then run the script. -->\n<base href="/">',
                    page, "charset")
    page = sub_once(r"<title>.*?</title>", f"<title>{esc(G['title'])}</title>", page, "title")
    page = sub_once(r'<meta name="description" content="[^"]*">',
                    f'<meta name="description" content="{esc(G["desc"])}">', page, "description")
    page = sub_once(r'<link rel="canonical" href="[^"]*">', f'<link rel="canonical" href="{url}">', page, "canonical")
    page = sub_once(r'<meta property="og:title" content="[^"]*">',
                    f'<meta property="og:title" content="{esc(G["h1"])}">', page, "og:title")
    page = set_alternates(page, f"/{G['slug']}/")
    page = page.replace('<a href="/es/" lang="es"', f'<a href="/es/{G["slug"]}/" lang="es"', 1)
    page = sub_once(r'<meta property="og:description" content="[^"]*">',
                    f'<meta property="og:description" content="{esc(G["desc"])}">', page, "og:description")
    page = sub_once(r'<meta property="og:url" content="[^"]*">', f'<meta property="og:url" content="{url}">',
                    page, "og:url")
    page = og_picture(page, game, "en")
    ld = {
        "@context": "https://schema.org",
        "@graph": [
            {"@type": "WebPage", "@id": url + "#page", "url": url, "name": G["title"], "description": G["desc"],
             "inLanguage": "en", "isPartOf": {"@id": f"{SITE}/#site"}, "about": f"{G['label']} (Belize lottery)"},
            {"@type": "BreadcrumbList", "itemListElement": [
                {"@type": "ListItem", "position": 1, "name": "Missing Numbers", "item": f"{SITE}/"},
                {"@type": "ListItem", "position": 2, "name": G["h1"], "item": url}]},
        ],
    }
    page = sub_once(r'<script type="application/ld\+json">.*?</script>',
                    '<script type="application/ld+json">\n' + json.dumps(ld, ensure_ascii=False) + "\n</script>",
                    page, "JSON-LD")
    # wordmark stays the same look but is no longer the page's main heading
    page = sub_once(r"<h1>Missing <em>Numbers</em></h1>", '<p class="bname">Missing <em>Numbers</em></p>',
                    page, "brand h1")
    page = sub_once(HEADER_END,
                    r'\1' + f'\n    <div class="game-hd"><h1>{esc(G["h1"])}</h1><p>{esc(G["when"])}</p></div>',
                    page, "</header>")
    d = latest_draw(draws, game)
    latest = latest_sentence(d) if d else "The latest result appears here after the next draw."
    about = "".join(f"<p>{esc(p)}</p>" for p in G["about"])
    panel = (f'  <section class="panel gameabout" aria-labelledby="gaTitle">\n'
             f'    <div class="panel-head"><h2 id="gaTitle">About {esc(G["label"])} results</h2></div>\n'
             f'    <p id="gaLatest">{latest}</p>\n'
             f'    {about}\n'
             f'  </section>\n\n')
    page = sub_once(r"(  <footer>)", lambda m: panel + m.group(1), page, "<footer>")
    # footer links: mark this page instead of the home page
    page = sub_once(r'<a href="/" aria-current="page">', '<a href="/">', page, "home link")
    page = sub_once(rf'<a href="/{G["slug"]}/">', f'<a href="/{G["slug"]}/" aria-current="page">', page, "game link")
    return absolute_links(page)


# ---------- Spanish pages: /es/ and /es/<game>/ (text from data/i18n/es.json) ----------
ES_SKIP = {"_meta", "_review", "game_pages", "dates", "push_alert_titles"}


def es_dict(es):
    flat = {}
    for sec, items in es.items():
        if sec in ES_SKIP or not isinstance(items, dict):
            continue
        for k, v in items.items():
            if k.startswith("_") or not isinstance(v, str) or k == "Weh Play? helper line":
                continue
            flat.setdefault(k, v)
    return flat


def latest_sentence_es(d, dates):
    """Same wording as MN_ES.latestSentence in scripts/i18n_runtime.js."""
    t = datetime.date.fromisoformat(d["date"])
    day = f"{dates['days'][(t.weekday() + 1) % 7]} {t.day} de {dates['months'][t.month - 1]} de {t.year}"
    n = shown_nums(d)
    g = d["game"]
    if g == "boledo":
        val = n[0].zfill(2)
    elif g == "pick3":
        val = "-".join(n)
    elif g == "fantasy5":
        val = " ".join(x.zfill(2) for x in n) + (f", letra {d['letter']}" if d.get("letter") else "")
    else:
        val = "1er premio " + n[0].zfill(4)
        if len(n) > 1:
            val += ", 2do " + n[1].zfill(4)
        if len(n) > 2:
            val += ", 3er " + n[2].zfill(4)
    return f"Último resultado: <b>{esc(val)}</b>, sorteado el {day}."


def unesc(s):
    return s.replace("&quot;", '"').replace("&#39;", "'").replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&")


def translate_static(page, flat):
    """Swap whole English lines in the page's own text and labels (exact matches only).
    The browser layer (es/i18n.js) handles everything app.js draws later."""
    exact = {unesc(k).strip(): v.strip() for k, v in flat.items() if "{" not in k}

    def text(m):
        raw = m.group(0)
        core = unesc(raw).strip()
        if core in exact:
            lead = raw[:len(raw) - len(raw.lstrip())]
            trail = raw[len(raw.rstrip()):]
            return lead + esc(exact[core]).replace("&quot;", '"') + trail
        return raw

    # sentences with links or bold parts inside stay whole, for es/i18n.js to translate in one go
    kept = []
    mixed = r"<(span|p|small|li|label|h1|h2)\b[^>]*>(?=[^<]*\w[^<]*<(?:a|b|em|strong)\b)(?:[^<]|<(a|b|em|strong)\b[^>]*>[^<]*</\2>)*</\1>"
    page = re.sub(mixed, lambda m: kept.append(m.group(0)) or f"\x01{len(kept) - 1}\x01", page)
    out, pos = [], 0
    for m in re.finditer(r"<(script|style)\b.*?</\1>|<[^>]+>", page, flags=re.S | re.I):
        out.append(re.sub(r"[^<>]+", text, page[pos:m.start()]))
        tag = m.group(0)
        if not m.group(1) and not tag.startswith(("<meta", "<link", "<!")):
            tag = re.sub(r'\b(aria-label|title|placeholder|alt)="([^"]*)"',
                         lambda a: f'{a.group(1)}="{esc(exact[unesc(a.group(2)).strip()])}"'
                         if unesc(a.group(2)).strip() in exact else a.group(0), tag)
        out.append(tag)
        pos = m.end()
    out.append(re.sub(r"[^<>]+", text, page[pos:]))
    return re.sub(r"\x01(\d+)\x01", lambda m: kept[int(m.group(1))], "".join(out))


def build_es(home, game, draws, es, i18n_ver):
    flat, dates, P = es_dict(es), es["dates"], es["page"]
    G = GAMES[game] if game else None
    path = f"/{G['slug']}/" if G else "/"
    url = f"{SITE}/es{path}"
    page = home
    attr = f' data-page-game="{game}"' if game else ""
    page = sub_once(r'<html lang="en">', f'<html lang="es"{attr}>', page, "<html>")
    page = sub_once(r'<meta charset="utf-8">',
                    '<meta charset="utf-8">\n<!-- Spanish page built by scripts/build_game_pages.py from index.html and '
                    'data/i18n/es.json. Do not edit by hand. -->\n<base href="/">', page, "charset")
    if G:
        E = es["game_pages"][game]
        title, desc, og_title = E["title"], E["desc"], E["h1"]
    else:
        title = P[next(k for k in P if k.startswith("Belize Lottery Results"))]
        desc = P[next(k for k in P if k.startswith("Latest Belize Boledo"))]
        og_title = P["Belize Lottery Missing Numbers"]
    og_desc = desc if G else P[next(k for k in P if k.startswith("Latest Boledo, Sunday"))]
    page = sub_once(r"<title>.*?</title>", f"<title>{esc(title)}</title>", page, "title")
    page = sub_once(r'<meta name="description" content="[^"]*">', f'<meta name="description" content="{esc(desc)}">', page, "description")
    page = sub_once(r'<link rel="canonical" href="[^"]*">', f'<link rel="canonical" href="{url}">', page, "canonical")
    page = sub_once(r'<meta property="og:title" content="[^"]*">', f'<meta property="og:title" content="{esc(og_title)}">', page, "og:title")
    page = sub_once(r'<meta property="og:description" content="[^"]*">', f'<meta property="og:description" content="{esc(og_desc)}">', page, "og:description")
    page = sub_once(r'<meta property="og:url" content="[^"]*">', f'<meta property="og:url" content="{url}">', page, "og:url")
    if G:
        page = og_picture(page, game, "es")
    page = sub_once(r'(<meta property="og:site_name" content="[^"]*">)', r'\1\n<meta property="og:locale" content="es_419">', page, "og:site_name")
    page = set_alternates(page, path)
    if G:
        ld = {"@context": "https://schema.org", "@graph": [
            {"@type": "WebPage", "@id": url + "#page", "url": url, "name": title, "description": desc,
             "inLanguage": "es", "isPartOf": {"@id": f"{SITE}/#site"}, "about": f"{G['label']} (Belize lottery)"},
            {"@type": "BreadcrumbList", "itemListElement": [
                {"@type": "ListItem", "position": 1, "name": "Missing Numbers", "item": f"{SITE}/es/"},
                {"@type": "ListItem", "position": 2, "name": E["h1"], "item": url}]}]}
    else:
        ld = {"@context": "https://schema.org", "@graph": [
            {"@type": "WebPage", "@id": url + "#page", "url": url, "name": title, "description": desc,
             "inLanguage": "es", "isPartOf": {"@id": f"{SITE}/#site"}}]}
    page = sub_once(r'<script type="application/ld\+json">.*?</script>',
                    '<script type="application/ld+json">\n' + json.dumps(ld, ensure_ascii=False) + "\n</script>", page, "JSON-LD")
    # pill: ES is this page, EN links to the English twin
    page = sub_once(r'<nav class="lang-b".*?</nav>',
                    f'<nav class="lang-b" id="langNav" aria-label="Idioma / Language"><a href="{path}" lang="en" hreflang="en" '
                    f'aria-label="English" data-lang="en">EN</a><span lang="es" aria-current="page" aria-label="Español">ES</span></nav>',
                    page, "lang pill")
    # the brand name and comments stay as written
    page = sub_once(r"<h1>Missing <em>Numbers</em></h1>",
                    '<p class="bname" data-no-i18n>Missing <em>Numbers</em></p>' if G else '<h1 data-no-i18n>Missing <em>Numbers</em></h1>',
                    page, "brand h1")
    if G:
        page = sub_once(HEADER_END, lambda m: m.group(1) + f'\n    <div class="game-hd"><h1>{esc(E["h1"])}</h1><p>{esc(E["when"])}</p></div>', page, "</header>")
        d = latest_draw(draws, game)
        latest = latest_sentence_es(d, dates) if d else "El último resultado aparece aquí después del próximo sorteo."
        label = flat.get(G["label"], G["label"])
        about = "".join(f"<p>{esc(p)}</p>" for p in E["about"])
        panel = (f'  <section class="panel gameabout" aria-labelledby="gaTitle">\n'
                 f'    <div class="panel-head"><h2 id="gaTitle">Sobre los resultados del {esc(label)}</h2></div>\n'
                 f'    <p id="gaLatest">{latest}</p>\n'
                 f'    {about}\n'
                 f'  </section>\n\n')
        page = sub_once(r"(  <footer>)", lambda m: panel + m.group(1), page, "<footer>")
    # footer game links go to the Spanish pages
    page = sub_once(r'<a href="/" aria-current="page">', '<a href="/es/">', page, "home link")
    for g in ORDER:
        page = sub_once(rf'<a href="/{GAMES[g]["slug"]}/">', f'<a href="/es/{GAMES[g]["slug"]}/">', page, "game link")
    page = sub_once(rf'<a href="/es{path}">', f'<a href="/es{path}" aria-current="page">', page, "current link")
    page = translate_static(page, flat)
    # privacy and terms links go to the Spanish copies
    page = page.replace('href="terms.html"', 'href="es/terms.html"').replace('href="privacy.html"', 'href="es/privacy.html"')
    # Spanish layer loads first, so app.js draws straight into Spanish
    page = sub_once(r'(<script src="app\.js[^"]*"></script>)', rf'<script src="es/i18n.js?v={i18n_ver}"></script>\n\1', page, "app.js tag")
    return absolute_links(page)


def write_if_changed(out, html):
    out.parent.mkdir(parents=True, exist_ok=True)
    old = out.read_text(encoding="utf-8") if out.exists() else ""
    if html != old:
        out.write_text(html, encoding="utf-8", newline="\n")
        print("updated", out.relative_to(ROOT).as_posix())
    else:
        print("unchanged", out.relative_to(ROOT).as_posix())


def build_spanish(home, draws):
    es = json.loads((ROOT / "data" / "i18n" / "es.json").read_text(encoding="utf-8"))
    runtime = (ROOT / "scripts" / "i18n_runtime.js").read_text(encoding="utf-8")
    data = {"dict": es_dict(es), "dates": es["dates"]}
    js = ("/* Built by scripts/build_game_pages.py from data/i18n/es.json + scripts/i18n_runtime.js. Do not edit by hand. */\n"
          "window.MN_ES=" + json.dumps(data, ensure_ascii=False, separators=(",", ":")) + ";\n" + runtime)
    write_if_changed(ROOT / "es" / "i18n.js", js)
    ver = hashlib.sha1(js.encode("utf-8")).hexdigest()[:8]
    write_if_changed(ROOT / "es" / "index.html", build_es(home, None, draws, es, ver))
    for game in ORDER:
        write_if_changed(ROOT / "es" / GAMES[game]["slug"] / "index.html", build_es(home, game, draws, es, ver))


def main():
    # link-preview pictures with the latest result first, so the pages can point at them (8 Dec 2026)
    try:
        sys.path.insert(0, str(ROOT / "scripts"))
        import build_share_images
        print("pictures:", build_share_images.build())
    except Exception as e:      # never let a picture problem stop the pages
        print("Link-preview pictures not rebuilt:", e)
    home = (ROOT / "index.html").read_text(encoding="utf-8")
    draws = json.loads((ROOT / "draws.json").read_text(encoding="utf-8")).get("draws", [])
    for game in ORDER:
        write_if_changed(ROOT / GAMES[game]["slug"] / "index.html", build(home, game, draws))
    try:
        update_sitemap(draws)
    except Exception as e:      # never let the sitemap stop the pages
        print("WARNING: sitemap not updated:", e)
    # Spanish pages: a problem here must never stop the English pages above
    try:
        build_spanish(home, draws)
    except (Exception, SystemExit) as e:
        print("WARNING: Spanish pages not rebuilt:", e)


if __name__ == "__main__":
    main()
