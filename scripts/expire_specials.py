#!/usr/bin/env python3
"""Delete special games / offers whose 'removeAt' time has passed from data/specials.json.

The site already hides an expired special by itself at 'removeAt' (Belize time), so this
job only tidies the file. Runs every morning from .github/workflows/expire-specials.yml.
Times in the file are Belize time (UTC-6 all year): "YYYY-MM-DDTHH:MM" or "YYYY-MM-DD"
(a date alone means the end of that day).
"""
import datetime
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FILE = os.path.join(ROOT, "data", "specials.json")
BZ = datetime.timezone(datetime.timedelta(hours=-6))


def remove_time(s):
    m = re.fullmatch(r"(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}))?", str(s or ""))
    if not m:
        return None
    y, mo, d = int(m[1]), int(m[2]), int(m[3])
    h, mi = (int(m[4]), int(m[5])) if m[4] else (23, 59)
    return datetime.datetime(y, mo, d, h, mi, tzinfo=BZ)


def main():
    now = datetime.datetime.now(BZ)
    if len(sys.argv) > 1:  # for testing: a Belize time to pretend it is
        now = remove_time(sys.argv[1]) or now
    try:
        with open(FILE, encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        print("No specials file.")
        return
    keep, gone = [], []
    for s in data.get("specials") or []:
        t = remove_time(s.get("removeAt"))
        (gone if t is not None and now >= t else keep).append(s)
    if not gone:
        print("Nothing expired.")
        return
    data["specials"] = keep
    data["updated"] = now.date().isoformat()
    with open(FILE, "w", encoding="utf-8", newline="\n") as f:
        f.write(json.dumps(data, indent=1, ensure_ascii=False) + "\n")
    names = ", ".join(s.get("name") or s.get("id") or "?" for s in gone)
    print("Removed: " + names)
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as f:
            f.write("## Expired specials removed\n\n" + names + "\n")


if __name__ == "__main__":
    main()
