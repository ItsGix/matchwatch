#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ItsGix
"""How well does the engine read streams it has never seen?  Invented servers of many shapes, sent through
invented lines of many kinds, with the truth known for each: what was really lost, what really came late.

    python test/bench.py                 the whole table
    python test/bench.py fixed60 skip    only these server shapes
    python test/bench.py --pc            the PC's side: ways a game client sends
    python test/bench.py --check         exit 1 unless every promise below holds (run_tests.py calls this)
    python test/bench.py --dump skip loss3 > x.txt     the stream itself, to replay by hand

A server shape is how a game's server sends when nothing is wrong. A line is what happens to that on the way.
The engine is run on each pair and its report set beside the truth. Set AWK to choose the awk.
Everything here is invented: documentation addresses, no real game's packets.
"""
import os, random, re, shutil, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PC = "192.168.1.50"; SRV = "203.0.113.128"; T0 = 1794320000.0; DUR = 300.0


# ------------------------------------------------------------------ servers: when each update is sent
# each returns a list of (send time, packets in this update, is_update); extras have is_update False
def fixed(hz, per=1, dur=DUR, start=0.0):
    return [(start + i / hz, per, True) for i in range(int(dur * hz))]

def s_fixed10(r):   return fixed(10)
def s_fixed20(r):   return fixed(20)
def s_cod(r):       return fixed(1000 / 48.0, 2)               # two packets an update, as Call of Duty was seen to send
def s_fixed30(r):   return fixed(30)
def s_fixed60(r):   return fixed(60)
def s_fixed64(r):   return fixed(64)
def s_fixed128(r):  return fixed(128)

def s_twosome(r):
    # one update in ten is two packets, the rest one
    return [(i / 60.0, 2 if r.random() < 0.1 else 1, True) for i in range(int(DUR * 60))]

def s_skip(r):
    # the Rocket League servers seen: a clock of 65 a second, one slot in ten left empty, at no fixed interval,
    # but never two empty in a row and almost never two skips next to each other
    out = []; since = 9
    for i in range(int(DUR * 65)):
        if since >= 2 and r.random() < 0.125: since = 0; continue
        since += 1; out.append((i / 65.0, 1, True))
    return out

def s_skipper(r):
    # a slot left empty on a strict count: every eleventh
    return [(i / 65.0, 1, True) for i in range(int(DUR * 65)) if i % 11 != 10]

def s_rareskip(r):
    # the same habit, rarely: one slot in fifty, never two together
    out = []; since = 9
    for i in range(int(DUR * 60)):
        if since >= 3 and r.random() < 0.021: since = 0; continue
        since += 1; out.append((i / 60.0, 1, True))
    return out

def s_alt(r):
    # a 16 ms clock, an update every second or third tick as it falls (what two Amsterdam servers seemed to do)
    out = []; t = 0.0
    while t < DUR:
        out.append((t, 2, True)); t += 0.016 * (2 if r.random() < 0.5 else 3)
    return out

def s_alt23(r):
    out = []; t = 0.0; i = 0
    while t < DUR:
        out.append((t, 1, True)); t += 0.016 * (2 if i % 2 == 0 else 3); i += 1
    return out

def s_extras(r):
    # updates on a 48 ms beat, and for fifteen seconds in every thirty-five a small packet about once an
    # update at any point of the beat (seen on a Call of Duty server in the United States)
    out = fixed(1000 / 48.0, 2)
    t = 20.0
    while t < DUR:
        u = t
        while u < t + 15:
            out.append((u, 1, False)); u += 0.048 * (0.5 + r.random())
        t += 35
    return sorted(out)

def s_extrasalways(r):
    out = fixed(30)
    u = 0.0
    while u < DUR:
        out.append((u, 1, False)); u += 0.1 * (0.5 + r.random())
    return sorted(out)

def s_irregular(r):
    # no beat at all: the server sends when something has changed
    out = []; t = 0.0
    while t < DUR:
        out.append((t, 1, True)); t += r.uniform(0.008, 0.060)
    return out

def s_varpkts(r):
    # one update is one to four packets, by how much there is to say
    return [(i / 20.0, r.choice((1, 1, 2, 2, 3, 4)), True) for i in range(int(DUR * 20))]

def s_ramp(r):
    # the rate climbs through the match, as it does where fewer players are left to tell about
    out = []; t = 0.0
    while t < DUR:
        out.append((t, 1, True)); t += 1.0 / (20 + 40 * t / DUR)
    return out

def s_steps(r):
    return fixed(20, dur=60) + fixed(30, dur=100, start=60) + fixed(60, dur=140, start=160)

def s_lobby(r):
    return fixed(10, dur=45) + fixed(64, dur=255, start=45)

def s_serverjit(r):
    # the server's own sending is uneven by a few ms, on a steady clock
    return [(i / 60.0 + r.uniform(0, 0.004), 1, True) for i in range(int(DUR * 60))]

def s_peer(r):
    # the "server" is another player's machine, sending as its frame rate allows
    out = []; t = 0.0; fps = 100.0
    while t < DUR:
        out.append((t, 1, True)); fps = min(144, max(60, fps + r.uniform(-4, 4))); t += (1 / fps) * r.uniform(0.9, 1.1)
    return out

SERVERS = [("fixed10", s_fixed10), ("fixed20", s_fixed20), ("cod", s_cod), ("fixed30", s_fixed30), ("fixed60", s_fixed60),
           ("fixed64", s_fixed64), ("fixed128", s_fixed128), ("twosome", s_twosome), ("skip", s_skip), ("skipper", s_skipper), ("rareskip", s_rareskip),
           ("alt", s_alt), ("alt23", s_alt23), ("extras", s_extras), ("extrasalways", s_extrasalways), ("varpkts", s_varpkts),
           ("ramp", s_ramp), ("steps", s_steps), ("lobby", s_lobby), ("serverjit", s_serverjit), ("irregular", s_irregular),
           ("peer", s_peer)]
GRIDLESS = ("irregular", "peer", "alt", "extrasalways")
ODD = ("alt23",)                           # two interval lengths turn about: a beat of a kind, counted roughly          # no beat: missing updates cannot be estimated, and should not be claimed


# ------------------------------------------------------------------ lines: what happens on the way
class Line:
    """delay(t) in seconds for a packet sent at t, or None when it is lost"""
    def __init__(self, r, jit=0.0003, spike=(0, 0), loss=0.0, bursts=None, holds=None, bloat=None, cuts=None, tick=0.0):
        self.r = r; self.jit = jit; self.spike = spike; self.loss = loss
        self.tick = tick                # the line passes packets on only at whole multiples of this (some wireless and satellite links)
        self.bursts = bursts or []      # (start, length, loss share inside)
        self.holds = holds or []        # (start, length): everything sent inside is held and let go together at the end
        self.bloat = bloat or []        # (start, length, peak seconds): delay climbs to the peak and falls back
        self.cuts = cuts or []          # (start, length): nothing gets through
    def delay(self, t):
        r = self.r
        for a, d in self.cuts:
            if a <= t < a + d: return None
        for a, d, p in self.bursts:
            if a <= t < a + d and r.random() < p: return None
        if r.random() < self.loss: return None
        x = abs(r.gauss(0, self.jit))
        if self.spike[0] and r.random() < self.spike[0]: x += r.expovariate(1 / self.spike[1])
        for a, d in self.holds:
            if a <= t < a + d: x += (a + d) - t
        for a, d, pk in self.bloat:
            if a <= t < a + d: x += pk * (1 - abs(2 * (t - a) / d - 1)) * r.uniform(0.7, 1.0)
        if self.tick: x = (int((t + x) / self.tick) + 1) * self.tick - t
        return x

def every(first, step, n=99): return [first + i * step for i in range(n) if first + i * step < DUR - 5]
LINES = [
    ("clean",   lambda r: Line(r)),
    ("home",    lambda r: Line(r, jit=0.0004, spike=(0.02, 0.003))),
    ("noisy",   lambda r: Line(r, jit=0.001, spike=(0.05, 0.005))),
    ("loss1",   lambda r: Line(r, loss=0.01)),
    ("loss3",   lambda r: Line(r, loss=0.03)),
    ("loss8",   lambda r: Line(r, loss=0.08)),
    ("bursts",  lambda r: Line(r, bursts=[(a, 0.8, 0.35) for a in every(25, 30)])),
    ("holds",   lambda r: Line(r, holds=[(a, 0.07) for a in every(12, 10)])),
    ("bloat",   lambda r: Line(r, bloat=[(a, 8.0, 0.080) for a in every(30, 45)])),
    ("cuts",    lambda r: Line(r, cuts=[(60, 0.25), (140, 0.4), (220, 0.18)])),
    ("outages", lambda r: Line(r, cuts=[(52, 1.5), (121, 1.5), (187, 1.5), (253, 3.8)])),
    ("ticks",   lambda r: Line(r, tick=0.010)),
    ("tickloss", lambda r: Line(r, tick=0.010, loss=0.03)),
]
CLEANLINES = ("clean", "home")


def build(server, line, seed=5, client=None):
    r = random.Random(seed)
    ev = dict(SERVERS)[server](r)
    ln = dict(LINES)[line](random.Random(seed + 1))
    out = []; last = 0.0
    truth = {"sent": 0, "lost": 0, "late15": 0, "late30": 0, "cuts": len(ln.cuts), "holds": len(ln.holds)}
    for t, per, isup in ev:
        d = ln.delay(t)
        if isup: truth["sent"] += 1
        if d is None:
            if isup: truth["lost"] += 1
            continue
        if isup and d >= 0.015: truth["late15"] += 1
        if isup and d >= 0.030: truth["late30"] += 1
        a = max(last + 0.00003, t + d); last = a + (per - 1) * 0.00005
        for p in range(per):
            size = (1267 if p == 0 else r.randint(200, 900)) if (isup and per > 1) else (r.randint(200, 900) if isup else r.randint(200, 600))
            out.append((T0 + a + p * 0.00005, "%.6f IP %s.30120 > %s.3074: UDP, length %d" % (T0 + a + p * 0.00005, SRV, PC, size)))
    cr = random.Random(seed + 2)
    for t in (client or c_steady)(cr):
        out.append((T0 + t, "%.6f IP %s.3074 > %s.30120: UDP, length %d" % (T0 + t, PC, SRV, cr.randint(60, 120))))
    out.sort()
    return [l for _, l in out], truth


# ------------------------------------------------------------------ clients: how the PC sends
def c_steady(r):
    return [i / 60.0 + abs(r.gauss(0, 0.0003)) for i in range(int(DUR * 60))]

def c_frames(r):
    # sends once a frame, and the frame rate wanders between 70 and 160
    out = []; t = 0.0; fps = 120.0
    while t < DUR:
        out.append(t); fps = min(160, max(70, fps + r.uniform(-6, 6))); t += (1 / fps) * r.uniform(0.85, 1.15)
    return out

def c_slow(r):
    return [i / 20.0 + abs(r.gauss(0, 0.001)) for i in range(int(DUR * 20))]

def c_dips(r):
    # 144 frames a second, falling to 35 for a couple of seconds in a fight: slow, but never stopped
    out = []; t = 0.0
    while t < DUR:
        out.append(t); t += (1 / 35.0 if int(t) % 30 in (10, 11) else 1 / 144.0) * r.uniform(0.9, 1.1)
    return out

def c_spectate(r):
    # dead or watching: for eight seconds in every forty the game sends five times a second, not sixty
    out = []; t = 0.0
    while t < DUR:
        out.append(t); t += (0.2 if 22 <= t % 40 < 30 else 1 / 60.0)
    return out

def c_keepalive(r):
    # a game that only sends when there is input, and a keepalive four times a second otherwise
    out = []; t = 0.0
    while t < DUR:
        out.append(t); t += (0.25 if r.random() < 0.08 else r.uniform(0.012, 0.022))
    return out

def c_pauses(r):
    # a PC that really stops: three hitches of 150 to 400 ms, with the game sending normally around them
    out = []; t = 0.0; stops = {50: 0.25, 130: 0.4, 210: 0.15}
    while t < DUR:
        out.append(t); k = int(t)
        if k in stops and t - k < 1 / 60.0: t += stops.pop(k)
        t += 1 / 60.0
    return out

def c_stutter(r):
    # a PC with a hitch of 120 to 200 ms every ten seconds
    out = []; t = 0.0; nxt = 10.0
    while t < DUR:
        out.append(t)
        if t >= nxt: t += r.uniform(0.12, 0.2); nxt += 10
        t += 1 / 100.0
    return out

def c_doublestop(r):
    # stops for 300 ms, gets one packet out, stops for 300 ms more: every thirty seconds
    out = []; t = 0.0; nxt = 20.0
    while t < DUR:
        out.append(t)
        if t >= nxt: out.append(t + 0.3); t += 0.6; nxt += 30
        t += 1 / 60.0
    return out

CLIENTS = [("steady", c_steady, 0), ("frames", c_frames, 0), ("slow", c_slow, 0), ("dips", c_dips, 0), ("spectate", c_spectate, 0),
           ("keepalive", c_keepalive, 0), ("pauses", c_pauses, 3), ("stutter", c_stutter, 29), ("doublestop", c_doublestop, 20)]     # name, maker, real pauses over 100 ms


# ------------------------------------------------------------------ running the engine
def find_awk():
    if os.environ.get("AWK"): return os.environ["AWK"].split()
    for cand in (["busybox", "awk"], ["gawk"], ["awk"]):
        if shutil.which(cand[0]):
            try:
                if subprocess.run(cand + ["BEGIN { print 1 }"], capture_output=True, text=True, timeout=20).stdout.strip() == "1": return cand
            except Exception: pass
    sys.exit("no awk found")

NUM = {"missing": r"Missing updates\s+([0-9.]+|n/a)", "late": r"Late updates\s+([0-9.]+)", "clump": r"Arrived in clumps\s+([0-9.]+)",
       "jit": r"Timing jitter\s+([0-9.]+)", "rate": r"Update rate\s+([0-9.]+)", "server": r"SERVER RHYTHM\s+(\d+)", "pc": r"YOUR PC\s+(\d+)",
       "stut": r"Stutters over 50 ms\s+(\d+)", "frz": r"Stutters over 50 ms\s+\d+\s+\((\d+)", "pauses": r"Pauses over 100 ms\s+(\d+)",
       "rough": r"Rough stretches\s+([0-9.]+)"}

def engine(awk, lines, tmp):
    src = os.path.join(tmp, "s.txt").replace(os.sep, "/")
    open(src, "w", encoding="utf-8", newline="\n").write("\n".join(lines) + "\n")
    none = os.path.join(tmp, "none").replace(os.sep, "/")
    p = subprocess.run(awk + ["-v", "REPLAY=1", "-v", "DATA=" + none, "-v", "RUN=" + none, "-f", "files/analyze.awk", src], cwd=ROOT, capture_output=True, text=True)
    res = {"err": p.stderr.strip()[-200:], "sessions": len(re.findall(r"^START ", p.stdout, re.M)), "ends": len(re.findall(r"^END .* overall=", p.stdout, re.M))}
    # the longest match in the output is the one judged (a lobby before it may be a session of its own)
    reps = p.stdout.split("==================== matchwatch ====================")
    best = max(reps[1:], key=lambda s: int((re.search(r", (\d+)m (\d+)s analysed", s) or [0, 0, 0])[1]) * 60 + int((re.search(r", (\d+)m (\d+)s analysed", s) or [0, 0, 0])[2]), default="")
    for k, rx in NUM.items():
        m = re.search(rx, best)
        res[k] = (None if (not m or m.group(1) == "n/a") else float(m.group(1)))
    return res


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    check = "--check" in sys.argv; awk = find_awk(); bad = []
    if "--dump" in sys.argv:
        lines, _ = build(args[0], args[1] if len(args) > 1 else "clean"); sys.stdout.write("\n".join(lines) + "\n"); return 0
    with tempfile.TemporaryDirectory() as tmp:
        if "--pc" in sys.argv or check:
            print("%-10s %4s %7s %6s   %s" % ("client", "pc", "pauses", "real", "server"))
            for name, fn, real in CLIENTS:
                if args and name not in args and not check: continue
                lines, _ = build("fixed60", "clean", client=fn); e = engine(awk, lines, tmp)
                print("%-10s %4s %7s %6d   %s" % (name, fmt(e["pc"]), fmt(e["pauses"]), real, fmt(e["server"])))
                # a client that never stops is never given a pause; one that does is given about as many as it had
                if e["err"]: bad.append("pc/%s: awk said %s" % (name, e["err"]))
                elif real == 0 and (e["pc"] is None or e["pc"] < 97 or e["pauses"]): bad.append("pc/%s: a PC that never paused scored %s with %s pauses" % (name, fmt(e["pc"]), fmt(e["pauses"])))
                elif real and (e["pauses"] is None or abs(e["pauses"] - real) > max(1, 0.2 * real)): bad.append("pc/%s: %s pauses read, %d real" % (name, fmt(e["pauses"]), real))
            if "--pc" in sys.argv: return report(bad, check)
        print("%-13s %-7s %6s | %7s %6s | %5s %5s | %4s %4s | %5s %s" % ("server", "line", "score", "missing", "truth", "late", "clump", "stut", "frz", "rate", ""))
        table = {}
        for sname, _ in SERVERS:
            if args and sname not in args: continue
            for lname, _ in LINES:
                if args and len(args) > 1 and any(a in dict(LINES) for a in args) and lname not in args: continue
                lines, tr = build(sname, lname); e = engine(awk, lines, tmp)
                true = 100.0 * tr["lost"] / max(1, tr["sent"])
                table[(sname, lname)] = (e, tr, true)
                note = e["err"] or ("" if e["ends"] == 1 else "%d matches" % e["ends"])
                print("%-13s %-7s %6s | %7s %6.2f | %5s %5s | %4s %4s | %5s %s" % (sname, lname, fmt(e["server"]), fmt(e["missing"], 2), true, fmt(e["late"], 2), fmt(e["clump"], 2), fmt(e["stut"]), fmt(e["frz"]), fmt(e["rate"], 1), note))
                if not check: continue
                c = "%s/%s" % (sname, lname)
                if e["err"]: bad.append(c + ": awk said " + e["err"]); continue
                # a server sending under 15 packets a second is not taken for a match at all (MIN_DOWN_PPS): known, and
                # left so, because a game's lobby and relay chatter sits just under that line
                if sname == "fixed10": continue
                if e["server"] is None: bad.append(c + ": no report"); continue
                # 1. nothing wrong on the way: whatever the server's shape, it is a clean match
                if lname in CLEANLINES:
                    if e["server"] < 96: bad.append(c + ": clean line scored %d" % e["server"])
                    # (a habit as rare as one slot in fifty cannot be told from loss for sure in five minutes: a trace is left)
                    if (e["missing"] or 0) > (0.3 if sname == "rareskip" else 0.15): bad.append(c + ": clean line, %.2f%% read as missing" % e["missing"])
                    if e["frz"] or e["stut"]: bad.append(c + ": clean line, stutters or freezes read")
                # 2. what was really lost is read as lost, to within a fifth (where the server has a beat to count by)
                if lname in ("loss1", "loss3", "loss8") and sname not in GRIDLESS and sname not in ODD and sname != "extras":
                    # a server with empty slots of its own is harder: what is habit and what is loss is told by sums,
                    # and a habit as rare as one slot in fifty cannot be told from loss once there is real loss too
                    slack = 0.55 if sname in ("skip", "skipper") else 0.2
                    lim = (true + 2.0) if sname == "rareskip" else true + max(0.25, slack * true)
                    if e["missing"] is None or e["missing"] > lim or e["missing"] < true - max(0.25, 0.2 * true): bad.append(c + ": %.2f%% lost, read as %s" % (true, fmt(e["missing"], 2)))
                # where there is no beat, nothing is claimed
                # (a line that passes packets on in ticks gives any stream a beat of its own: there it may be counted)
                if sname in GRIDLESS and lname not in ("ticks", "tickloss") and e["missing"] is not None: bad.append(c + ": no beat, yet %.2f%% read as missing" % e["missing"])
                # 3. a line that cuts out is given its freezes, and never scores as clean
                if lname == "cuts":
                    if e["frz"] is None or abs(e["frz"] - 3) > 1: bad.append(c + ": 3 cuts, %s freezes read" % fmt(e["frz"]))
                    if e["server"] > 92: bad.append(c + ": three cuts scored %d" % e["server"])
                # 3b. an outage of a second and more, with the PC still sending, is a freeze at any rate (it used
                # to take its own window under the engine's floor of 15 packets a second and go uncounted)
                if lname == "outages":
                    if e["frz"] is None or e["frz"] < 3: bad.append(c + ": 4 outages, %s freezes read" % fmt(e["frz"]))
                    if e["server"] > 85: bad.append(c + ": four outages scored %d" % e["server"])
                # 3c. a line that passes packets on in ticks of 10 ms makes a steady server's intervals uneven, not
                # its beat: nothing is missing, and what is really lost is still read (where a slot is longer than a tick)
                if sname in ("fixed20", "cod", "fixed30", "fixed60", "fixed64", "twosome"):
                    if lname == "ticks" and (e["server"] < 90 or (e["missing"] is None or e["missing"] > 0.25)): bad.append(c + ": ticks alone scored %d, %s%% missing" % (e["server"], fmt(e["missing"], 2)))
                    if lname == "tickloss" and (e["missing"] is None or abs(e["missing"] - true) > 0.3 * true or e["server"] > 80): bad.append(c + ": %.2f%% lost behind ticks, read as %s, scored %d" % (true, fmt(e["missing"], 2), e["server"]))
                # 4. real loss always costs
                if lname == "loss3" and sname not in GRIDLESS and sname not in ODD and e["server"] > 80: bad.append(c + ": 3%% lost scored %d" % e["server"])
        if check:
            # 5. the same trouble reads about the same whatever the server's rate (plain servers only). Not heavy
            # loss, where two updates lost together are a freeze of 150 ms at 20 a second and nothing at 128; and
            # a hold of 70 ms is one update late at 20 a second and four at 60, so more room is given there.
            plain = ("fixed20", "cod", "fixed30", "fixed60", "fixed64", "fixed128")
            for lname, room in (("noisy", 8), ("loss1", 8), ("bloat", 12), ("holds", 32)):
                sc = [table[(s, lname)][0]["server"] for s in plain if (s, lname) in table and table[(s, lname)][0]["server"] is not None]
                if sc and max(sc) - min(sc) > room: bad.append("%s: scores from %d to %d across plain servers" % (lname, min(sc), max(sc)))
    return report(bad, check)

def fmt(v, d=0): return "-" if v is None else ("%.*f" % (d, v))
def report(bad, check):
    if check:
        for b in bad: print("FAIL", b)
        print("%d promises broken" % len(bad) if bad else "bench: every promise kept")
    return 1 if (check and bad) else 0

if __name__ == "__main__":
    sys.exit(main())
