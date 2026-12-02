#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ItsGix
"""Two of the script's own commands, run for real against the stand-in tools in test/stub (0.51.1).

Which stop the route is measured to when the server answers nothing: a stop that answers a trace may still
ignore pings, and the route then had no score at all. The furthest stop that does answer pings is taken.

Removing a match from the history: the line goes, the others stay, the match's record goes, and nothing the
rewrite worked from is left behind.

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
    def mw(*a, dead=""):
        env = dict(os.environ, MW_PY=px(sys.executable), MW_CONF=conf, MW_LIB=root + "/files", MW_RUN=run, MW_DATA=data, MW_PING_DEAD=dead,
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
    finally:
        # the pings stop when their folder goes
        for i in (1, 2, 3): shutil.rmtree(os.path.join(run, "probe.%d" % i), ignore_errors=True)
        time.sleep(2.5); shutil.rmtree(base, ignore_errors=True)
    print("%d FAILED" % len(bad) if bad else "probe and history: all as it should be")
    return 1 if bad else 0

if __name__ == "__main__":
    sys.exit(main())
