#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ItsGix
"""Three of the script's own commands, run for real against the stand-in tools in test/stub (0.51.1).

Which stop the route is measured to when the server answers nothing: a stop that answers a trace may still
ignore pings, and the route then had no score at all. The furthest stop that does answer pings is taken.

Removing a match from the history: the line goes, the others stay, the match's record goes, and nothing the
rewrite worked from is left behind.

The table of datacentres the ping range judges by (0.52.1): a datacentre that answers badly the first time is
asked again, one that gives no answer keeps what it measured last time, for a week, and the pings are not
all sent at once.

Too far away to be inside a ping (0.53.0): a datacentre whose ping is impossible beside the others' is not
reasoned from, and the least a ping can be by distance alone, worked out by the script with a cosine series,
is set beside the same figure from Python's own maths for places all over the world.

Naming several matches at once (0.54.0): the ones asked for and no others, each for that match only, one
that is not in the history or is on a port nobody has named left alone, and all of it undone again.

    python test/probe_test.py          exit 1 when something is not as it should be

Everything is invented: documentation addresses, a history of six matches.
"""
import os, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
T = "\t"

def main():
    sh = shutil.which("dash") or shutil.which("busybox") or shutil.which("sh")
    if not sh: print("no shell to run the script with: skipped"); return 0
    cmd0 = [sh, "ash"] if os.path.basename(sh).startswith("busybox") else [sh]
    px = lambda p: p.replace(os.sep, "/")
    base = px(tempfile.mkdtemp(prefix="mwprobe")); run = base + "/run"; data = base + "/data"
    os.makedirs(run + "/www"); os.makedirs(data + "/matches")
    conf = base + "/conf"; root = px(ROOT)
    open(conf, "w", encoding="utf-8", newline="\n").write("DEVICE_IP=192.168.1.50\nNOTIFY_START=0\nMATCH_MODE=0\nNET_WATCH=0\n")
    row = ["0", "600", "590", "192.168.1.50", "198.51.100.10", "44998", "GB", "London", "Vultr Holdings LLC", "AS20473", "20.8", "0.3", "0", "0", "0", "0", "0",
           "60", "1", "0", "server", "5", "0.2", "0", "4", "0.3", "0", "0.1", "0", "0", "100", "100", "100", "100", "100", "100", "1", "clean", "Clean match.",
           "51.5074", "-0.1278", "United Kingdom", "1", "2", "9", "0", "-", "-"]
    starts = [1794000000 + i * 1000 for i in range(6)]
    def history():
        open(os.path.join(data, "sessions.tsv"), "w", encoding="utf-8", newline="\n").write("".join(T.join([str(s)] + row[1:]) + "\n" for s in starts))
        for s in starts: open(os.path.join(data, "matches", "%d.json" % s), "w", newline="\n").write("{}\n")
    bad = []
    def check(what, ok, got=""):
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "   got: " + str(got)[:300]))
        if not ok: bad.append(what)
    def mw(*a, dead="", mute="", late=""):
        env = dict(os.environ, MW_PY=px(sys.executable), MW_CONF=conf, MW_LIB=root + "/files", MW_RUN=run, MW_DATA=data, MW_PING_DEAD=dead, MW_PING_MUTE=mute, MW_PING_LATE=late,
                   MW_SELF=root + "/files/matchwatch", PATH=os.path.join(ROOT, "test", "stub") + os.pathsep + os.environ["PATH"])
        if a[0] == "_probe_start":
            # it leaves pings running behind it, which would hold a captured output open for as long as they run
            subprocess.run(cmd0 + [root + "/files/matchwatch"] + list(a), env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, cwd=ROOT, timeout=120)
            return ""
        r = subprocess.run(cmd0 + [root + "/files/matchwatch"] + list(a), env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True, cwd=ROOT, timeout=120)
        return r.stdout + r.stderr
    def far(sid):
        d = os.path.join(run, "probe.%d" % sid)
        rd = lambda n: open(os.path.join(d, n)).read().strip() if os.path.exists(os.path.join(d, n)) else ""
        return rd("far.kind"), rd("far.ip")
    try:
        # the stand-in trace: 192.168.100.1, 198.51.100.1 (the provider's first), 198.51.100.10, 203.0.113.9,
        # and never the server, which answers no ping either
        out = mw("_probe_start", "1", "203.0.113.128", "192.168.1.50", "44998", "named"); k = far(1); mw("_probe_stop", "1")
        check("every stop answers pings: the route is measured to the last one", k == ("hop", "203.0.113.9"), (k, out[-200:]))
        out = mw("_probe_start", "2", "203.0.113.128", "192.168.1.50", "44998", "named", dead="203.0.113.9"); k = far(2); mw("_probe_stop", "2")
        check("the last stop ignores pings: the one before it is taken", k == ("hop", "198.51.100.10"), (k, out[-200:]))
        out = mw("_probe_start", "3", "203.0.113.128", "192.168.1.50", "44998", "named", dead="203.0.113.9 198.51.100.10"); k = far(3); mw("_probe_stop", "3")
        check("no stop past the provider's first answers: the trace's last, as before", k == ("hop", "203.0.113.9"), (k, out[-200:]))
        # removing a match
        history()
        out = mw("forget", "match", str(starts[2]))
        left = [l.split(T)[0] for l in open(os.path.join(data, "sessions.tsv")).read().split("\n") if l]
        check("removing a match takes its line and no other", left == [str(s) for i, s in enumerate(starts) if i != 2], (left, out[-200:]))
        check("and its record", not os.path.exists(os.path.join(data, "matches", "%d.json" % starts[2])) and os.path.exists(os.path.join(data, "matches", "%d.json" % starts[3])))
        out = mw("forget", "match", "1")
        left2 = [l.split(T)[0] for l in open(os.path.join(data, "sessions.tsv")).read().split("\n") if l]
        check("a match that is not there removes nothing", left2 == left and "nothing to remove" in out, (left2, out[-200:]))
        over = [f for f in os.listdir(data) if f.startswith("sessions.tsv.")]
        check("nothing the rewrite worked from is left behind", over == [], over)
        # naming several matches at once
        history()
        open(os.path.join(data, "sessions.tsv"), "a", encoding="utf-8", newline="\n").write(T.join(["1794009000"] + row[1:5] + ["1234"] + row[6:]) + "\n")
        mgf = os.path.join(data, "matchgames")
        names = lambda: sorted(tuple(l.split(T)) for l in open(mgf, encoding="utf-8").read().split("\n") if l)
        hist = lambda: open(os.path.join(run, "www", "history.json"), encoding="utf-8").read()
        out = mw("matchgames", "%d/%d/1/1794009000" % (starts[0], starts[1]), "Gears", "of", "War")
        check("several matches are named at once, and only those", names() == [(str(starts[0]), "Gears of War"), (str(starts[1]), "Gears of War")], (names(), out[-200:]))
        check("it says how many, and how many it left alone", "Recorded 2 matches as Gears of War." in out and "2 left as they were" in out, out[-300:])
        check("the history shows the name on those two and the label on the rest", hist().count('"game":"Gears of War","label":"Call of Duty"') == 2 and hist().count('"game":"Call of Duty","label":"Call of Duty"') == 4, hist()[:200])
        pl = os.path.join(data, "playing")
        check("nothing carries on to later matches", not os.path.exists(pl) or open(pl).read().strip() == "", open(pl).read() if os.path.exists(pl) else "")
        out = mw("_action", "matchgames", "%d/%d" % (starts[1], starts[3]), "", "", "Rocket League")
        check("the page's own action does the same, and a second name replaces the first", names() == [(str(starts[0]), "Gears of War"), (str(starts[1]), "Rocket League"), (str(starts[3]), "Rocket League")], (names(), out[-200:]))
        out = mw("matchgames", "1794009000", "Some", "Game")
        check("a match on a port nobody has named is not named", names()[0:1] == [(str(starts[0]), "Gears of War")] and len(names()) == 3 and "none of those can be named" in out, (names(), out[-200:]))
        out = mw("matchgames", "%d;reboot" % starts[0], "X")
        check("anything but match starts is refused", "usage" in out and len(names()) == 3, out[-200:])
        out = mw("matchgames", "%d/%d/%d" % (starts[0], starts[1], starts[5]))
        check("no name puts them back, and leaves the others", names() == [(str(starts[3]), "Rocket League")] and "2 matches are back" in out, (names(), out[-200:]))
        over = [f for f in os.listdir(data) if f.startswith("matchgames.")]
        check("nothing the rewrite worked from is left behind", over == [], over)
        os.remove(mgf); history()
        # the table of datacentres. Before: Honolulu measured an hour ago, Tokyo eight days ago. Now London
        # gives three late replies the first time, Madrid nothing the first time, Honolulu and Tokyo nothing at all
        now = int(time.time()); hour = str(now - 3600)
        open(os.path.join(data, "regions.tsv"), "w", encoding="utf-8", newline="\n").write(
            T.join(("hon-hi-us", "Honolulu", "US", "North America", "21.31", "-157.86", "203.0.113.50", "181.5", "0.4", "4", hour)) + "\n" +
            T.join(("hnd-jp", "Tokyo", "JP", "Asia", "35.68", "139.69", "203.0.113.51", "228.1", "0.5", "4", str(now - 8 * 86400))) + "\n")
        # and a ping host that is not where its line says: "Sydney", answering in 6 ms like Manchester
        open(os.path.join(data, "regions.local"), "w", encoding="utf-8", newline="\n").write("zz-far|Sydney copy|AU|Oceania|-33.87|151.21|man-uk-ping.vultr.com\n")
        t0 = time.time()
        out = mw("regions", "measure", late="lon-gb-ping.vultr.com", mute="mad-es-ping.vultr.com", dead="hnd-jp-ping.vultr.com")
        took = time.time() - t0
        reg = {l.split(T)[1]: l.split(T) for l in open(os.path.join(data, "regions.tsv"), encoding="utf-8").read().split("\n") if l}
        want = 1 + sum(1 for l in open(os.path.join(ROOT, "files", "regions.list"), encoding="utf-8") if "|" in l and not l.startswith("#"))
        g = lambda c: reg.get(c, [""] * 12)
        check("every datacentre has its line", len(reg) == want and all(len(r) == 12 for r in reg.values()), (len(reg), want, out[-200:]))
        odd = sorted(c for c, r in reg.items() if r[11] != "1")
        check("a ping host that cannot be where its line says is not reasoned from, nor one with no ping, and every other is", odd == ["Sydney copy", "Tokyo"], odd)
        # the least a ping can be, by distance alone: the script's figure beside Python's
        import math
        def arc(a1, o1, a2, o2):
            p1, p2, dl = math.radians(a1), math.radians(a2), math.radians(o1 - o2)
            return 6371 * math.acos(max(-1.0, min(1.0, math.sin(p1) * math.sin(p2) + math.cos(p1) * math.cos(p2) * math.cos(dl))))
        ok = [r for r in reg.values() if r[11] == "1"]; off = []
        for la, lo in ((39.04, -77.49), (22.32, 114.17), (-33.92, 18.42), (53.35, -6.26), (-36.85, 174.76), (-17.71, 178.06), (64.15, -21.94), (1.35, 103.82), (51.5, -0.12), (-54.8, -68.3), (71.0, 25.8)):
            w = max(arc(la, lo, float(r[4]), float(r[5])) / 100 - float(r[7]) - 5 for r in ok)
            got = mw("_floor", str(la), str(lo), "40").split()
            if len(got) != 2 or abs(int(got[0]) - max(0, w)) > 1 or (got[1] == "1") != (w > 40 and abs(w - 40) > 0.01): off.append((la, lo, round(w, 2), got))
        check("the least a ping can be by distance alone agrees with Python's maths, all over the world", off == [], off)
        check("a place that is not known has no such figure", mw("_floor", "-", "-", "40").strip() == "", mw("_floor", "-", "-", "40"))
        check("three late replies the first time: asked again, and the lower ping taken", g("London")[7] == "4.1" and g("London")[9] == "4", g("London"))
        check("no answer the first time: asked again", g("Madrid")[7] == "28.5" and g("Madrid")[9] == "4", g("Madrid"))
        check("no answer either time: what it measured an hour ago holds, with its own time", g("Honolulu")[7] == "181.5" and g("Honolulu")[9] == "0" and g("Honolulu")[10] == hour, g("Honolulu"))
        check("no answer, and last measured over a week ago: no ping", g("Tokyo")[7] == "-", g("Tokyo"))
        check("one that answers is as before", g("Frankfurt")[7] == "14.8" and g("Frankfurt")[9] == "4" and int(g("Frankfurt")[10] or 0) >= now, g("Frankfurt"))
        check("the pings are started one after another, not all at once", took >= want * 0.2 - 0.5, took)
        left = [f for f in os.listdir(run) if f.startswith("regions.")] + [f for f in os.listdir(data) if f.startswith("regions.tsv.")]
        check("nothing of the measuring is left behind", left == [], left)
    finally:
        # the pings stop when their folder goes
        for i in (1, 2, 3): shutil.rmtree(os.path.join(run, "probe.%d" % i), ignore_errors=True)
        time.sleep(2.5); shutil.rmtree(base, ignore_errors=True)
    print("%d FAILED" % len(bad) if bad else "probe and history: all as it should be")
    return 1 if bad else 0

if __name__ == "__main__":
    sys.exit(main())
