#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ItsGix
"""Replay every invented scenario through the engine and compare what it concludes with what is on file.

    python test/run_tests.py            compare; exit 1 on any difference
    python test/run_tests.py --update   write the results as the new expectation (read the diff before committing)
    python test/run_tests.py --quick    leave out a slow group whose every input is as it was when it last passed

The slow checks are in three groups, each with the files it reads: the engine (the replays and the bench: most
of the run), the script (its commands against the stand-in tools, and the labels) and the ping buffer's
program. A group that passes leaves the hash of its inputs in test/.passed, which git ignores. With --quick a
group whose hash is the same is skipped and said to be; one whose inputs have changed runs as always, so
--quick can be used every time. Without it everything runs, which is what GitHub does on every push.

The engine prints a report per match; only the lines that state a conclusion are compared (START, END, MOVED,
TAIL, EARLY, FILTER, SWEEP and the score lines), so wording can change without every expectation changing.
It runs on BusyBox awk when there is one (that is what a router has), else gawk, else awk; set AWK to choose.
Also checked: the bench (test/bench.py: invented servers of many shapes on lines of many kinds, with the truth
known for each), that the shell files parse, the dashboard parses, the ping buffer's program passes its own
test and is the one shipped, and dist/ is what build.py makes from the tree.
"""
import glob, hashlib, json, os, re, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXP = os.path.join(ROOT, "test", "expected")
GAMES = ["-v", "GAMES=files/games.list"]
# scenario -> extra awk arguments
SCENARIOS = {
    "good": [], "badserver": [], "clump": [], "badpc": [], "frag": [], "lobby": [], "noise": [], "fps": [],
    "handshake": [], "short": [], "move": [], "extras": [], "extraslost": [], "faster": [], "peers": [],
    "twomatches": [], "lobbyrough": [], "ending": [], "gamepause": [], "pcfreeze": [], "cadence": [],
    "cadencelost": [], "windingdown": [], "tick64": [], "tick128": [], "tick128lost": [], "habitpause": [], "habitlobby": [], "playstop": [], "playstop2": [], "latefault": [],
    "sweep": GAMES + ["-v", "GEOF=test/geo_sweep.tsv"],
    "bursts": GAMES,
    "blameline": ["-v", "PROBESUM=test/sum_blameclean.txt"],
    "blameserver": ["-v", "PROBESUM=test/sum_blamelazy.txt"],
    "blameroute": ["-v", "PROBESUM=test/sum_blameclean.txt"],
    "stuck": GAMES + ["-v", "FCH=1"],
    "unstuck": GAMES + ["-v", "FCH=1"],
}
KEEP = re.compile(r"^(START|END|MOVED|TAIL|EARLY|FILTER|SWEEP|BLAME|Verdict|SERVER RHYTHM|ROUTE|YOUR LINE|YOUR PC) ")

def find_awk():
    if os.environ.get("AWK"): return os.environ["AWK"].split()
    for cand in (["busybox", "awk"], ["gawk"], ["awk"]):
        if shutil.which(cand[0]):
            try:
                if subprocess.run(cand + ["BEGIN { print 1 }"], capture_output=True, text=True, timeout=20).stdout.strip() == "1": return cand
            except Exception: pass
    sys.exit("no awk found")

def run(cmd, **kw):
    return subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, **kw)

def scenario(awk, name, extra, tmp):
    gen = run([sys.executable, "test/gen.py", name])
    if gen.returncode != 0: return None, "gen.py failed: " + gen.stderr[-300:]
    # forward slashes: awk reads a backslash in a -v value as the start of an escape
    src = os.path.join(tmp, name + ".txt").replace(os.sep, "/")
    open(src, "w", encoding="utf-8", newline="\n").write(gen.stdout)
    none = os.path.join(tmp, "none").replace(os.sep, "/")
    out = run(awk + ["-v", "REPLAY=1", "-v", "DATA=" + none, "-v", "RUN=" + none] + extra + ["-f", "files/analyze.awk", src])
    if out.returncode != 0 or out.stderr.strip(): return None, "awk said: " + (out.stderr.strip() or "exit %d" % out.returncode)[-400:]
    # Two sessions that begin in the same second come out in whichever order that awk walks its arrays, and
    # are numbered in that order (seen: BusyBox awk and gawk disagree on "noise"). So the number is dropped
    # and the lines sorted: what is compared is what was concluded, not the order it was said in.
    keep = sorted(re.sub(r"\b(\d{10})_\d+\b", r"\1", l) for l in out.stdout.split("\n") if KEEP.match(l))
    return "".join(l + "\n" for l in keep), ""

def main():
    update = "--update" in sys.argv; quick = "--quick" in sys.argv and not update
    awk = find_awk(); bad = []
    print("awk:", " ".join(awk))
    os.makedirs(EXP, exist_ok=True)
    sh = shutil.which("dash") or shutil.which("busybox") or shutil.which("sh")
    # the slow groups and everything each one reads (see the top of this file)
    def sig(pats, extra):
        h = hashlib.sha256(extra.encode())
        for p in sorted(set(os.path.relpath(f, ROOT).replace(os.sep, "/") for pat in pats for f in glob.glob(os.path.join(ROOT, pat)) if os.path.isfile(f))):
            h.update(p.encode()); h.update(open(os.path.join(ROOT, p), "rb").read())
        return h.hexdigest()
    SIG = {
        "engine": sig(["files/analyze.awk", "files/games.list", "test/gen.py", "test/bench.py", "test/run_tests.py", "test/expected/*.txt", "test/sum_*.txt", "test/geo_*.tsv"], " ".join(awk)),
        "script": sig(["files/*", "test/stub/*", "test/filter_test.py", "test/probe_test.py", "test/label_test.py", "test/run_tests.py"], " ".join(awk) + " " + str(sh)),
        "buffer": sig(["bpf/*.py", "files/pb.oct", "test/run_tests.py"], ""),
    }
    stampf = os.path.join(ROOT, "test", ".passed")
    try: stamp = json.load(open(stampf, encoding="utf-8"))
    except Exception: stamp = {}
    skipped = []; ran = {}
    def skip(group, what):
        if quick and stamp.get(group) == SIG[group]:
            if group not in skipped: skipped.append(group)
            print("skip", what, "- nothing it reads has changed since it last passed"); return True
        ran.setdefault(group, len(bad)); return False
    with tempfile.TemporaryDirectory() as tmp:
        for name, extra in ({} if skip("engine", "the engine's %d replays" % len(SCENARIOS)) else SCENARIOS).items():
            got, err = scenario(awk, name, extra, tmp)
            path = os.path.join(EXP, name + ".txt")
            if got is None: bad.append(name); print("FAIL", name, "-", err); continue
            if update: open(path, "w", encoding="utf-8", newline="\n").write(got); print("wrote", name); continue
            want = open(path, encoding="utf-8").read() if os.path.exists(path) else None
            if want == got: print("ok  ", name)
            else:
                bad.append(name); print("FAIL", name)
                w = (want or "(no expectation on file)\n").split("\n"); g = got.split("\n")
                for i in range(max(len(w), len(g))):
                    a = w[i] if i < len(w) else ""; b = g[i] if i < len(g) else ""
                    if a != b: print("   expected:", a); print("   got:     ", b)
    # the rest: things that have each gone wrong once
    def check(label, ok, why=""):
        print("ok  " if ok else "FAIL", label, ("- " + why) if (why and not ok) else "")
        if not ok: bad.append(label)
    for f in ("files/matchwatch", "files/matchwatch.init", "files/ntp.hotplug", "luci-app-matchwatch/root/usr/libexec/rpcd/luci.matchwatch"):
        if not os.path.exists(os.path.join(ROOT, f)): continue
        cmd = [sh, "ash", "-n", f] if os.path.basename(sh).startswith("busybox") else [sh, "-n", f]
        r = run(cmd); check("shell parses: " + f, r.returncode == 0, r.stderr[-300:])
    for f in ("files/matchwatch", "files/analyze.awk", "files/report.awk", "luci-app-matchwatch/htdocs/luci-static/resources/matchwatch/dashboard.js"):
        check("no carriage returns: " + f, b"\r" not in open(os.path.join(ROOT, f), "rb").read())
    if shutil.which("node"):
        js = "luci-app-matchwatch/htdocs/luci-static/resources/matchwatch/dashboard.js"
        r = run(["node", "-e", "new Function(require('fs').readFileSync(process.argv[1],'utf8'))", js]); check("dashboard parses", r.returncode == 0, r.stderr[-300:])
    # servers of many shapes on lines of many kinds, each with the truth known (test/bench.py says what is promised)
    if not skip("engine", "the bench"):
        r = run([sys.executable, "test/bench.py", "--check"], env=dict(os.environ, AWK=" ".join(awk)))
        check("bench: every promise kept", r.returncode == 0, " | ".join(l for l in r.stdout.split("\n") if l.startswith("FAIL"))[-900:])
    # the script's own filter commands, against a stand-in firewall that remembers (test/filter_test.py)
    if not skip("script", "the script's filter commands"): r = run([sys.executable, "test/filter_test.py"]); check("filter: a change taken in two steps", r.returncode == 0, " | ".join(l for l in (r.stdout + r.stderr).split("\n") if l.startswith("FAIL") or "Error" in l)[-900:])
    if not skip("script", "the script's probe, history and naming commands"): r = run([sys.executable, "test/probe_test.py"]); check("probe target and removing a match", r.returncode == 0, " | ".join(l for l in (r.stdout + r.stderr).split("\n") if l.startswith("FAIL") or "Error" in l)[-900:])
    if not skip("script", "the labels"): r = run([sys.executable, "test/label_test.py"], env=dict(os.environ, AWK=" ".join(awk))); check("labels: the engine, the reports and the script name each game the same", r.returncode == 0, " | ".join(l for l in (r.stdout + r.stderr).split("\n") if l.startswith("FAIL") or "Error" in l)[-900:])
    if not skip("buffer", "the ping buffer program's test"): r = run([sys.executable, "bpf/pb_test.py"]); check("ping buffer program test", r.returncode == 0, (r.stdout + r.stderr)[-300:])
    with tempfile.TemporaryDirectory() as tmp:
        o = os.path.join(tmp, "pb.oct"); r = run([sys.executable, "bpf/pb_prog.py", "--oct", o])
        check("shipped pb.oct is what bpf/pb_prog.py makes", r.returncode == 0 and open(o, "rb").read() == open(os.path.join(ROOT, "files/pb.oct"), "rb").read())
    # dist/ must be the tree's own build: routers install it. Built into a copy so a failing run leaves dist/ alone.
    with tempfile.TemporaryDirectory() as tmp:
        cp = os.path.join(tmp, "tree")
        shutil.copytree(ROOT, cp, ignore=shutil.ignore_patterns(".git", "node_modules", "__pycache__"))
        r = subprocess.run([sys.executable, "build.py"], cwd=cp, capture_output=True, text=True)
        same = r.returncode == 0 and all(open(os.path.join(cp, "dist", n), "rb").read() == open(os.path.join(ROOT, "dist", n), "rb").read() for n in ("version", "matchwatch-install.sh"))
        check("dist/ is what build.py makes from this tree", same, (r.stdout + r.stderr)[-300:])
        ver = open(os.path.join(ROOT, "dist", "version")).read().split()
        check("dist/version carries the installer's SHA-256", len(ver) == 2 and ver[1] == hashlib.sha256(open(os.path.join(ROOT, "dist", "matchwatch-install.sh"), "rb").read()).hexdigest())
    if update: print("expectations written: read `git diff test/expected` before committing"); return 0
    # a group that ran in a run with no failure has passed: remember what it read. One that ran in a failing run is forgotten.
    for g in ran:
        if bad: stamp.pop(g, None)
        else: stamp[g] = SIG[g]
    try: open(stampf, "w", encoding="utf-8", newline="\n").write(json.dumps(stamp, indent=1, sort_keys=True) + "\n")
    except OSError: pass
    print(("%d FAILED: " % len(bad)) + ", ".join(bad) if bad else "all passed" + (" (left out as unchanged: " + ", ".join(skipped) + ")" if skipped else ""))
    return 1 if bad else 0

if __name__ == "__main__":
    sys.exit(main())
