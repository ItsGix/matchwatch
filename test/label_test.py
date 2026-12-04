#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ItsGix
"""One list of labels, read in three places: do they agree, and is each game what it should be (0.53.1).

files/games.list says which game a server is from its port and who hosts it. The engine reads it
(analyze.awk: kindof, gamename, hostgame), the reports read it (report.awk: which_label) and the script
reads it (label_kind). Seven Gears of War matches on Microsoft's servers were named Call of Duty by a line
meant for Call of Duty's relays, and nothing would have said so.

Every port at the edge and in the middle of every line, against servers of eight hosts, is put to the engine
and the reports, which must give the same answer; a dozen are put to the script as well; and the ones that
have gone wrong are checked by name.

    python test/label_test.py          exit 1 when something is not as it should be

Everything is invented: documentation addresses, hosts named after what a lookup would say of them.
"""
import os, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
T = "\t"
HOSTS = {  # address: isp, org, AS (the three a lookup gives; the reports only ever have the last two)
    "198.51.100.1": ("Example Net", "Example Hosting Ltd", "AS64500 Example Hosting"),
    "198.51.100.2": ("Example Net", "Vultr Holdings LLC", "AS20473 The Constant Company, LLC"),
    "198.51.100.3": ("Example Net", "Microsoft Azure Cloud (eastus)", "AS8075 Microsoft Corporation"),
    "198.51.100.4": ("Example Net", "Google Cloud (europe-west2)", "AS396982 Google LLC"),
    "198.51.100.5": ("Example Net", "Riot Games, Inc", "AS6507 Riot Games, Inc"),
    "198.51.100.6": ("Example Net", "Blizzard Entertainment, Inc", "AS57976 Blizzard Entertainment, Inc"),
    "198.51.100.7": ("Example Net", "Cloudflare, Inc.", "AS13335 Cloudflare, Inc."),
    "198.51.100.8": ("Example Net", "Roblox", "AS22697 Roblox"),
}
NOBODY, VULTR, MS, CF = "198.51.100.1", "198.51.100.2", "198.51.100.3", "198.51.100.7"
GEARS = "Gears of War or another Microsoft-hosted game"
# port, server, kind, known by host (the lobby check judges it from its first server), name
WANT = [
    # named and recorded, never turned away: Call of Duty's relays share the host and the ports (0.54.1)
    (30005, MS, "relay", 0, GEARS), (30103, MS, "relay", 0, GEARS), (30141, MS, "relay", 0, GEARS), (30999, MS, "relay", 0, GEARS),
    (31000, MS, "relay", 0, "Call of Duty"), (44998, MS, "relay", 0, "Call of Duty"), (3074, MS, "relay", 0, "Call of Duty"),
    (30103, VULTR, "game", 1, "Call of Duty"), (44998, VULTR, "game", 1, "Call of Duty"),
    (30103, NOBODY, "game", 0, "Call of Duty"), (9102, NOBODY, "game", 0, "Fortnite or Rocket League"),
    (19300, CF, "voice", 0, ""), (19300, NOBODY, "none", 0, ""), (3478, NOBODY, "voice", 0, ""),
]
ENGINE = r'''BEGIN {
	while ((getline zl < CASES) > 0) { split(zl, zc, " "); zk = kindof(zc[1], zc[2]); print "CASE " zc[1] " " zc[2] " " (zk == "" ? "none" : zk) " " hostgame(zc[1], zc[2]) " " gamename(zc[1], zc[2]) }
	exit
}
'''
REPORT = r'''BEGIN {
	while ((getline zl < GEOT) > 0) { split(zl, zc, "\t"); ZH[zc[1]] = zc[8] " " zc[9] } close(GEOT)
	while ((getline zl < CASES) > 0) {
		split(zl, zc, " "); zi = which_label(zc[1], ZH[zc[2]])
		zk = !zi ? "none" : (GM[zi, 3] == "" ? "game" : GM[zi, 3])
		print "CASE " zc[1] " " zc[2] " " zk " " ((zk == "game" && GM[zi, 4] != "") ? 1 : 0) " " ((zi && zk != "voice") ? GM[zi, 1] : "")
	}
	exit
}
'''

def find_awk():
    if os.environ.get("AWK"): return os.environ["AWK"].split()
    for cand in (["busybox", "awk"], ["gawk"], ["awk"]):
        if shutil.which(cand[0]):
            try:
                if subprocess.run(cand + ["BEGIN { print 1 }"], capture_output=True, text=True, timeout=20).stdout.strip() == "1": return cand
            except Exception: pass
    sys.exit("no awk found")

def main():
    awk = find_awk(); px = lambda p: p.replace(os.sep, "/")
    base = px(tempfile.mkdtemp(prefix="mwlabel")); bad = []
    def check(what, ok, got=""):
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "   got: " + str(got)[:400]))
        if not ok: bad.append(what)
    def put(name, text):
        open(os.path.join(base, name), "w", encoding="utf-8", newline="\n").write(text); return base + "/" + name
    try:
        ports = set(w[0] for w in WANT)
        for l in open(os.path.join(ROOT, "files", "games.list"), encoding="utf-8"):
            if l.startswith("#") or "|" not in l: continue
            for r in l.split("|")[1].split(","):
                lo, hi = (int(x) for x in (r.split("-") + r.split("-"))[:2])
                ports.update((lo, hi, (lo + hi) // 2))
        cases = [(p, ip) for p in sorted(ports) for ip in sorted(HOSTS)]
        geo = put("geo.tsv", "".join(T.join((ip, "GB", "United Kingdom", "London", "51.5", "-0.1") + h) + "\n" for ip, h in sorted(HOSTS.items())))
        cf = put("cases.txt", "".join("%d %s\n" % c for c in cases))
        def ask(prog, text, extra):
            r = subprocess.run(awk + ["-v", "CASES=" + cf, "-v", "GAMES=files/games.list"] + extra + ["-f", prog, "-f", put(os.path.basename(prog) + ".ask", text)],
                               cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)
            out = {}
            for l in r.stdout.split("\n"):
                if l.startswith("CASE "):
                    w = l.split(" ", 5); out[(int(w[1]), w[2])] = (w[3], int(w[4]), w[5] if len(w) > 5 else "")
            return out, r.stderr.strip()
        eng, e1 = ask("files/analyze.awk", ENGINE, ["-v", "REPLAY=1", "-v", "DATA=" + base + "/none", "-v", "RUN=" + base + "/none", "-v", "GEOF=" + geo])
        rep, e2 = ask("files/report.awk", REPORT, ["-v", "GEOT=" + geo])
        check("the engine answers for every port and host", len(eng) == len(cases) and not e1, (len(eng), len(cases), e1[-300:]))
        check("the reports answer for every port and host", len(rep) == len(cases) and not e2, (len(rep), len(cases), e2[-300:]))
        odd = [(c, eng.get(c), rep.get(c)) for c in cases if eng.get(c) != rep.get(c)]
        check("the engine and the reports give every one of %d the same game" % len(cases), not odd, odd[:4])
        for p, ip, kind, byhost, name in WANT:
            check("port %d on %s: %s" % (p, HOSTS[ip][1], name or kind), eng.get((p, ip)) == (kind, byhost, name), eng.get((p, ip)))
        # the script's own reading of the list
        sh = shutil.which("dash") or shutil.which("busybox") or shutil.which("sh")
        if not sh: print("no shell to run the script with: the script's reading is not checked")
        else:
            cmd0 = [sh, "ash"] if os.path.basename(sh).startswith("busybox") else [sh]
            os.makedirs(base + "/run/www"); os.makedirs(base + "/data"); conf = put("conf", "DEVICE_IP=192.168.1.50\n"); root = px(ROOT)
            env = dict(os.environ, MW_CONF=conf, MW_LIB=root + "/files", MW_RUN=base + "/run", MW_DATA=base + "/data", MW_SELF=root + "/files/matchwatch",
                       PATH=os.path.join(ROOT, "test", "stub") + os.pathsep + os.environ["PATH"])
            off = []
            for p, ip, kind, byhost, name in WANT:
                r = subprocess.run(cmd0 + [root + "/files/matchwatch", "_label", str(p), " ".join(HOSTS[ip])], env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, cwd=ROOT, timeout=60)
                got = r.stdout.strip("\n")
                if got != ("%s|%s" % ("" if kind == "none" else kind, name)): off.append((p, HOSTS[ip][1], got, r.stderr[-120:]))
            check("the script gives the same for each of those", not off, off[:4])
    finally:
        shutil.rmtree(base, ignore_errors=True)
    print("all passed" if not bad else "%d failed" % len(bad))
    return 1 if bad else 0

if __name__ == "__main__":
    sys.exit(main())
