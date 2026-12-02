#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ItsGix
"""Makes files/cities.list: where every city named in the built-in lists of address ranges is.

A router used to ask Open-Meteo for each of those cities the first time someone stayed on places: about
forty lookups with one list, and a couple of hundred with five. This asks once, here, in the same way the
router would (ranges_cities in files/matchwatch: the name as given, then without a suffix, then its first
word, each with the country code), and the answers are shipped with the program. A router only asks for a
city this file does not have.

    python test/cityseed.py            rewrites files/cities.list (about 200 requests, city names only)

Run it again when a list is added to files/geofeeds.list. Lines: City|CC <tab> latitude <tab> longitude.
"""
import json, os, re, sys, time, urllib.parse, urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
UA = {"User-Agent": "matchwatch-cityseed"}
# A name and a country do not always say which town: the first answer for Ashburn, US is the one in Georgia,
# and the lists mean Virginia (their own region column says so). For these the answer in the named state or
# county is taken. Found by setting every answer beside the region its list gives (2 December 2026).
WHICH = {("US", "Ashburn"): "Virginia", ("US", "Springfield"): "Ohio", ("SE", "Spanga"): "Stockholm"}
# A name the lookup does not have at all, placed by hand. Bangalore (the lookup knows it as Bengaluru) is
# where files/regions.list has had Vultr's datacentre of that name.
HAND = {("IN", "Bangalore"): (12.97, 77.59)}

def get(url):
    with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60) as r: return r.read().decode("utf-8", "replace")

def feeds():
    for l in open(os.path.join(ROOT, "files", "geofeeds.list"), encoding="utf-8"):
        if l.startswith("#") or "|" not in l: continue
        f = (l.rstrip("\n").split("|") + ["", "", "", ""])[:5]
        if re.match(r"^https?://", f[1]): yield f[0], f[1], f[4]

def aws_cities():
    out = []
    for l in open(os.path.join(ROOT, "files", "aws.list"), encoding="utf-8"):
        a = l.rstrip("\n").split("|")
        if not l.startswith("#") and len(a) >= 3: out.append((a[2], a[1]))
    return out

def main():
    want = set()
    for name, url, how in feeds():
        if "aws" in how.split(","):
            c = aws_cities()
        else:
            c = []
            for l in get(url).split("\n"):
                a = l.split(",")
                if l.startswith("#") or len(a) < 4 or not re.match(r"^\d+\.\d+\.\d+\.\d+/\d+$", a[0]) or not re.match(r"^[A-Z][A-Z]$", a[1]): continue
                city = re.sub(r"[^A-Za-z .-]", "", a[3])          # as the router cleans it
                if city: c.append((a[1], city))
        print(name, len(set(c)), "cities"); want |= set(c)
    lines = []; missed = []
    for cc, city in sorted(want):
        got = HAND.get((cc, city))
        for q in (() if got else (city, city.split("-")[0], city.split(" ")[0])):
            try: j = json.loads(get("https://geocoding-api.open-meteo.com/v1/search?name=%s&count=%d&language=en&format=json&countryCode=%s" % (urllib.parse.quote(q), 20 if (cc, city) in WHICH else 1, cc)))
            except Exception as e: print("failed:", city, cc, e); j = {}
            rs = j.get("results") or [{}]; r = rs[0]
            if (cc, city) in WHICH:
                pick = [x for x in rs if WHICH[(cc, city)] in (x.get("admin1") or "") + " " + (x.get("admin2") or "")]
                if pick: r = pick[0]
                else: print("no", city, "in", WHICH[(cc, city)], "among", [(x.get("name"), x.get("admin1")) for x in rs])
            if "latitude" in r and "longitude" in r: got = (r["latitude"], r["longitude"]); break
            time.sleep(0.05)
        if got: lines.append("%s|%s\t%s\t%s\n" % (city, cc, got[0], got[1]))
        else: missed.append("%s, %s" % (city, cc))
        time.sleep(0.05)
    head = ("# Where the cities named in the built-in lists of address ranges are: City|CC <tab> latitude <tab> longitude.\n"
            "# Made by test/cityseed.py from Open-Meteo's place names, asked the way a router would ask, so that a\n"
            "# router need not. A city that is not here is still looked up by the router, once.\n")
    open(os.path.join(ROOT, "files", "cities.list"), "w", encoding="utf-8", newline="\n").write(head + "".join(lines))
    print(len(lines), "placed;", len(missed), "not found:", "; ".join(missed))

if __name__ == "__main__":
    sys.exit(main())
