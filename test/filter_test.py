#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ItsGix
"""The script's own filter commands, run for real against a stand-in firewall that remembers (test/stub/nft.py).

A change to what is let in is taken in two steps (0.51.0): what it newly turns away is refused at once where
a game measures its ping, and where it plays only once the game has measured again. This walks one invented
router through it: no filter, then Frankfurt only, a server tried meanwhile, the game measuring, a place
added back, a second narrowing left to time out, the owner's "now", staging switched off, the filter removed.

    python test/filter_test.py          exit 1 on the first thing that is not as it should be

Everything is invented: documentation addresses, a history of six matches on one port.
"""
import json, os, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
T = "\t"
LON, LONQ, FRA, FRAQ, PAR = "198.51.100.0/25", "198.51.100.128/25", "203.0.113.0/25", "203.0.113.128/25", "192.0.2.0/25"
# 0.52.0: a host where matches are played beside much else (refused on its game ports only), and one no game
# is known on (never refused: it only says where a server is)
BIGL, BIGF, PLL, BIGP = "198.18.10.0/24", "198.18.20.0/24", "198.18.30.0/24", "7000-8800,8811-9200"

def main():
    sh = shutil.which("dash") or shutil.which("busybox") or shutil.which("sh")
    if not sh: print("no shell to run the script with: skipped"); return 0
    cmd0 = [sh, "ash"] if os.path.basename(sh).startswith("busybox") else [sh]
    # forward slashes throughout: the shell reads a backslash in a path as an escape
    px = lambda p: p.replace(os.sep, "/")
    base = px(tempfile.mkdtemp(prefix="mwfilt")); run = base + "/run"; data = base + "/data"
    os.makedirs(run); os.makedirs(data)
    def put(name, text): open(os.path.join(data, name), "w", encoding="utf-8", newline="\n").write(text)
    conf = base + "/conf"; root = px(ROOT)
    def setconf(stage): open(conf, "w", encoding="utf-8", newline="\n").write("DEVICE_IP=192.168.1.50\nSTAY_STAGE=%d\n" % stage)
    setconf(1)
    put("ranges.cache", "".join(l + "\n" for l in (
        LON + T + "GB" + T + "London" + T + "Vultr" + T, LONQ + T + "GB" + T + "London" + T + "Google Cloud" + T + "30000-45000",
        FRA + T + "DE" + T + "Frankfurt" + T + "Vultr" + T, FRAQ + T + "DE" + T + "Frankfurt" + T + "Google Cloud" + T + "30000-45000",
        PAR + T + "FR" + T + "Paris" + T + "Vultr" + T,
        BIGL + T + "GB" + T + "London" + T + "Big Cloud" + T + BIGP + T + "m", BIGF + T + "DE" + T + "Frankfurt" + T + "Big Cloud" + T + BIGP + T + "m",
        PLL + T + "GB" + T + "London" + T + "Small Cloud" + T + T + "p")))
    put("cities.cache", "London|GB\t51.5074\t-0.1278\nFrankfurt|DE\t50.1109\t8.6821\nParis|FR\t48.8566\t2.3522\n")
    put("geo.cache", "198.51.100.10\tGB\tUnited Kingdom\tLondon\t51.5074\t-0.1278\tVultr\tVultr Holdings LLC\tAS20473\n"
                     "198.18.5.10\tES\tSpain\tMadrid\t40.42\t-3.70\tVultr\tVultr Holdings LLC\tAS20473\n")
    row = ["0", "600", "590", "192.168.1.50", "198.51.100.10", "44998", "GB", "London", "Vultr Holdings LLC", "AS20473", "20.8", "0.3", "0", "0", "0", "0", "0",
           "60", "1", "0", "server", "5", "0.2", "0", "4", "0.3", "0", "0.1", "0", "0", "100", "100", "100", "100", "100", "100", "1", "clean", "Clean match.",
           "51.5074", "-0.1278", "United Kingdom", "1", "2", "9", "0", "-", "-"]
    put("sessions.tsv", "".join(T.join([str(1794000000 + i * 1000)] + row[1:]) + "\n" for i in range(6)))
    # what the service notes when it first starts: nothing was being turned away
    put("stay.applied", ""); put("pingrange.applied", "")
    env = dict(os.environ, MW_PY=px(sys.executable), MW_CONF=conf, MW_LIB=root + "/files", MW_RUN=run, MW_DATA=data,
               MW_SELF=root + "/files/matchwatch", PATH=os.path.join(ROOT, "test", "stub") + os.pathsep + os.environ["PATH"])
    def mw(*a):
        r = subprocess.run(cmd0 + [root + "/files/matchwatch"] + list(a), env=env, capture_output=True, text=True, cwd=ROOT, timeout=120)
        return r.stdout + r.stderr
    def settle():
        # the whole ranges are loaded in the background: wait for that to finish
        time.sleep(0.6); t = time.time()
        while os.path.exists(os.path.join(run, "away.lock")) and time.time() - t < 40: time.sleep(0.2)
        time.sleep(0.6)
    def sets():
        p = os.path.join(base, "nftstate.json")
        return json.load(open(p, encoding="utf-8"))["sets"] if os.path.exists(p) else {}
    def staging(): return os.path.exists(os.path.join(run, "stage"))
    def backdate(sec):
        p = os.path.join(run, "stage"); a = open(p).read().split()
        open(p, "w", newline="\n").write("%d %s\n" % (int(time.time()) - sec, a[1] if len(a) > 1 else "0"))
    def hits(n): open(os.path.join(base, "awayp.hits"), "w").write(str(n))
    bad = []
    def check(what, ok, got=""):
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "   got: " + str(got)[:300]))
        if not ok: bad.append(what)
    try:
        # 1. nothing was turned away; now only Frankfurt is let in
        out = mw("stay", "Frankfurt"); settle(); s = sets()
        check("the change begins a stage", staging(), out[-300:])
        check("nothing is refused outright yet (the old filter refused nothing)", s.get("away") == [], s.get("away"))
        check("London and Paris are refused where the game measures", LON in s.get("awayp", []) and PAR in s.get("awayp", []), s.get("awayp"))
        check("Frankfurt is refused nowhere", FRA not in s.get("awayp", []) + s.get("away", []) and FRAQ not in s.get("awayq", []), s)
        check("the ping-only hosts outside are refused at once, on the game's ports", s.get("awayq") == [LONQ] and s.get("awayq_ports") == ["30000-45000"], (s.get("awayq"), s.get("awayq_ports")))
        check("the port matches are played on is known", s.get("matchports") == ["44998"], s.get("matchports"))
        check("a host with much else on it is refused outside, on its game ports only, and at once", s.get("awayr") == [BIGL] and s.get("awayr_ports") == BIGP.split(",") and BIGL not in s.get("awayp", []) + s.get("away", []), (s.get("awayr"), s.get("awayr_ports")))
        check("a host no game is known on is refused nowhere", not any(PLL in s.get(k, []) for k in ("away", "awayq", "awayr", "awayp")), s)
        mw("_lobby", "198.18.10.7", "9100", "192.168.1.50", "first"); s = sets()
        lj = open(os.path.join(run, "www", "lobby.json")).read() if os.path.exists(os.path.join(run, "www", "lobby.json")) else ""
        check("a server in such a range on a game port: said to be turned away, and no block made", "whole range is turned away" in lj and "198.18.10.0/24" not in s.get("blocked", []), (lj[:200], s.get("blocked")))
        cov = open(os.path.join(run, "www", "coverage.json")).read() if os.path.exists(os.path.join(run, "www", "coverage.json")) else ""
        check("the page counts its ranges among the game servers, and not the other host's", '"known":5,' in cov, cov[:200])
        check("the block played on in London is put off, not made", "198.51.100.0/24" not in s.get("blocked", []) and "198.51.100.0/24" in s.get("awayp", []), (s.get("blocked"), s.get("awayp")))
        # 2. the game, still open, heads for London and measures Madrid
        mw("_lobby", "198.51.100.10", "44998", "192.168.1.50", "first"); s = sets()
        check("a London server on the match port is let through meanwhile", "198.51.100.0/24" not in s.get("blocked", []), s.get("blocked"))
        mw("_lobby", "198.18.5.10", "30500", "192.168.1.50", "first"); s = sets()
        check("a server on no list, measured on another port, is refused there and not blocked", "198.18.5.0/24" in s.get("awayp", []) and "198.18.5.0/24" not in s.get("blocked", []), (s.get("awayp"), s.get("blocked")))
        mw("_stagecheck")
        check("it waits while the game has not measured", staging())
        check("and says so", "waiting for the game to measure" in mw("stage"), mw("stage"))
        # 3. the game measures: the rule turns its packets away
        hits(40); backdate(60); mw("_stagecheck"); settle(); s = sets()
        check("the game measuring ends the stage", not staging())
        check("London and Paris are refused outright now", LON in s.get("away", []) and PAR in s.get("away", []) and s.get("awayp") == [], (s.get("away"), s.get("awayp")))
        check("the blocks put off are made", "198.51.100.0/24" in s.get("blocked", []) and "198.18.5.0/24" in s.get("blocked", []), s.get("blocked"))
        check("what is in force is what is set", open(os.path.join(data, "stay")).read() == open(os.path.join(data, "stay.applied")).read())
        # 4. a place added back is let in at once, with nothing to wait for
        mw("stay", "add", "London"); settle(); s = sets()
        check("opening up needs no stage", not staging())
        check("London is let in at once and Paris still refused", LON not in s.get("away", []) and PAR in s.get("away", []) and "198.51.100.0/24" not in s.get("blocked", []), (s.get("away"), s.get("blocked")))
        # 5. narrowed again, and the game never measures: twenty-five minutes
        hits(0); mw("stay", "Frankfurt"); settle(); s = sets()
        check("narrowing again begins a stage, with Paris refused outright as before", staging() and PAR in s.get("away", []) and LON in s.get("awayp", []) and LON not in s.get("away", []), (s.get("away"), s.get("awayp")))
        backdate(1600); mw("_stagecheck"); settle(); s = sets()
        check("twenty-five minutes end it", not staging() and LON in s.get("away", []), s.get("away"))
        # 6. the owner's word
        mw("stay", "add", "London"); settle(); mw("stay", "Frankfurt"); settle()
        check("a third stage", staging())
        out = mw("stage", "now"); settle(); s = sets()
        check("'stage now' ends it", not staging() and LON in s.get("away", []) and "in force now" in out, (out, s.get("away")))
        # 7. staging switched off: a change is all at once
        setconf(0); mw("stay", "add", "London"); settle(); mw("stay", "Frankfurt"); settle(); s = sets()
        check("with stay_stage 0 there is no stage and London is refused at once", not staging() and LON in s.get("away", []) and s.get("awayp") == [], (s.get("away"), s.get("awayp")))
        # 8. the filter removed in the middle of a stage
        setconf(1); mw("stay", "add", "London"); settle(); mw("stay", "Frankfurt"); settle()
        check("a stage to remove the filter in", staging())
        mw("stay", "off"); settle(); s = sets()
        check("removing the filter ends the stage and empties the sets", not staging() and s.get("away") == [] and s.get("awayp") == [] and s.get("awayq") == [], s)
        check("and nothing is noted as in force", open(os.path.join(data, "stay.applied")).read() == "")
        check("the game-port ranges are emptied too", s.get("awayr") == [] and s.get("awayr_ports") == [], (s.get("awayr"), s.get("awayr_ports")))
        # 8b. a second change that comes while the first is still being loaded (0.52.1): it used to be dropped,
        # and the firewall stayed on the first
        setconf(0); open(os.path.join(base, "nft.slow"), "w").write("8")
        # the first is not waited for: the stand-in firewall takes eight seconds over its ranges, and the second comes then
        first = subprocess.Popen(cmd0 + [root + "/files/matchwatch", "stay", "Frankfurt"], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, cwd=ROOT)
        t = time.time()
        while not os.path.exists(os.path.join(base, "nft.loading")) and time.time() - t < 40: time.sleep(0.1)
        began = os.path.exists(os.path.join(base, "nft.loading"))
        mw("stay", "London"); again = os.path.exists(os.path.join(run, "away.again")) or os.path.exists(os.path.join(run, "away.lock"))
        try: first.wait(timeout=90)
        except subprocess.TimeoutExpired: first.kill()
        settle(); s = sets()
        check("a second change made while the first is loading is carried out too", began and FRA in s.get("away", []) and LON not in s.get("away", []), (began, again, s.get("away")))
        check("and nothing is left waiting", not os.path.exists(os.path.join(run, "away.again")) and not os.path.exists(os.path.join(run, "away.lock")))
        mw("stay", "off"); settle(); setconf(1)
        # 8c. too far away to be inside a highest ping (0.53.0). Ashburn is 5,900 km from a London that answers
        # in 4 ms, so its ping is 50 ms at the least; Dublin is near enough for anything; neither is within
        # 250 km of a measured datacentre, so neither has a ping that is known
        FAR, NEAR = "198.18.40.0/24", "198.18.50.0/24"
        rc0 = open(os.path.join(data, "ranges.cache"), encoding="utf-8").read(); cc0 = open(os.path.join(data, "cities.cache"), encoding="utf-8").read(); gc0 = open(os.path.join(data, "geo.cache"), encoding="utf-8").read()
        put("ranges.cache", rc0 + FAR + T + "US" + T + "Ashburn" + T + "Vultr" + T + "\n" + NEAR + T + "IE" + T + "Dublin" + T + "Vultr" + T + "\n")
        put("cities.cache", cc0 + "Ashburn|US\t39.04\t-77.49\nDublin|IE\t53.35\t-6.26\n")
        put("geo.cache", gc0 + "198.18.6.10\tUS\tUnited States\tAshburn\t39.04\t-77.49\tVultr\tVultr Holdings LLC\tAS20473\n")
        def table(v):
            now = str(int(time.time()))
            put("regions.tsv", "".join(T.join(x) + "\n" for x in (
                ("lon-gb", "London", "GB", "Europe", "51.51", "-0.13", "203.0.113.101", "4.1", "0.2", "4", now) + v,
                ("fra-de", "Frankfurt", "DE", "Europe", "50.11", "8.68", "203.0.113.101", "14.8", "0.2", "4", now) + v)))
        setconf(0); table(("1",))
        out = mw("pingrange", "0", "40"); settle(); s = sets()
        check("a highest ping turns away a range too far away to be inside it", FAR in s.get("away", []), (out[-200:], s.get("away")))
        check("and not one that is near enough, nor the ones whose ping is known and inside", not any(x in s.get("away", []) for x in (NEAR, LON, FRA, PAR)), s.get("away"))
        mw("_lobby", "198.18.6.10", "44998", "192.168.1.50", "first"); s = sets()
        lj = open(os.path.join(run, "www", "lobby.json")).read() if os.path.exists(os.path.join(run, "www", "lobby.json")) else ""
        check("a single server there is turned away too, and the page says it is by distance", "198.18.6.0/24" in s.get("blocked", []) and "by distance alone" in lj, (s.get("blocked"), lj[:300]))
        mw("unblock", "198.18.6.0/24")
        mw("pingrange", "0", "60"); settle(); s = sets()
        check("a highest ping it could be inside leaves it alone", FAR not in s.get("away", []), s.get("away"))
        mw("pingrange", "45", "0"); settle(); s = sets()
        check("a lowest ping alone rules nothing out by distance", FAR not in s.get("away", []) and NEAR not in s.get("away", []), s.get("away"))
        mw("pingrange", "off"); settle(); table(())
        mw("pingrange", "0", "40"); settle(); s = sets()
        check("a table from before 0.53.0, with nothing vouched for, rules nothing out", FAR not in s.get("away", []), s.get("away"))
        mw("pingrange", "off"); settle(); setconf(1)
        put("ranges.cache", rc0); put("cities.cache", cc0); put("geo.cache", gc0); os.remove(os.path.join(data, "regions.tsv"))
        # 9. a list in Amazon's form, read into ranges with the cities of aws.list
        put("geofeeds.local", "Test Cloud|https://example.invalid/aws.json|some game|9000-9100|aws,matches\n")
        mw("ranges", "refresh"); rc = sorted(l for l in open(os.path.join(data, "ranges.cache"), encoding="utf-8").read().split("\n") if l)
        want = sorted(T.join(x) for x in (("203.0.113.0/26", "GB", "London", "Test Cloud", "9000-9100", "m"), ("203.0.113.64/26", "GB", "London", "Test Cloud", "9000-9100", "m"),
                                          ("198.51.100.64/26", "US", "Los Angeles", "Test Cloud", "9000-9100", "m")))
        check("Amazon's form of list: rented servers' ranges only, each in its region's or local zone's city", rc == want, rc)
    finally:
        time.sleep(0.5); shutil.rmtree(base, ignore_errors=True)
    print("%d FAILED" % len(bad) if bad else "filter: all as it should be")
    return 1 if bad else 0

if __name__ == "__main__":
    sys.exit(main())
