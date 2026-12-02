#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ItsGix
"""A stand-in for nft that remembers: sets, their elements, and the table as it was loaded.

Enough of nft for test/filter_test.py to run the real script and look at what it left in the firewall:
loading a table from a file, add/delete/flush/get on sets (an address is "in" a set when a range in the
set covers it, as with an interval set), listing the table and the forward chain. The count on the rule
that names @awayp is read from the file awayp.hits beside the state, so a test can say "the game has
measured". Every call is also written to nft.log, as the old one-line stand-in did.
"""
import ipaddress, json, os, re, sys, time

run = os.environ.get("MW_RUN", ".")
base = os.path.join(run, "..")
state_f = os.path.join(base, "nftstate.json")
with open(os.path.join(base, "nft.log"), "a", encoding="utf-8", newline="\n") as lg: lg.write("NFT " + " ".join(sys.argv[1:]) + "\n")
# A test can ask for the next load of ranges from a file to take a while (the seconds in nft.slow), to do
# something else meanwhile; nft.loading says it has begun. Before the state is read, so that what other
# calls change in the meantime is not written over.
slow_f = os.path.join(base, "nft.slow")
if sys.argv[1:2] == ["-f"] and len(sys.argv) > 2 and sys.argv[2] != "-" and os.path.exists(slow_f) and os.path.exists(sys.argv[2]) \
        and "flush set inet matchwatch awayq" in open(sys.argv[2], encoding="utf-8").read():
    try: sec = float(open(slow_f).read().strip() or 0); os.remove(slow_f)
    except (OSError, ValueError): sec = 0
    open(os.path.join(base, "nft.loading"), "w").write("1"); time.sleep(sec)
st = {"table": None, "sets": {}}
if os.path.exists(state_f):
    with open(state_f, encoding="utf-8") as fh: st = json.load(fh)
def save():
    with open(state_f, "w", encoding="utf-8", newline="\n") as fh: json.dump(st, fh)

def elems(text):
    m = re.search(r"\{(.*)\}", text, re.S)
    out = []
    for e in (m.group(1) if m else text).split(","):
        e = re.sub(r"\s+timeout\s+\S+", "", e).strip()
        if e: out.append(e)
    return out
def covers(el, x):
    if "." in el or "." in x:
        try: return ipaddress.ip_network(x, strict=False).subnet_of(ipaddress.ip_network(el, strict=False))
        except ValueError: return False
    lo, _, hi = el.partition("-"); a, _, b = x.partition("-")
    try: return int(lo) <= int(a) and int(b or a) <= int(hi or lo)
    except ValueError: return False
def need():
    if st["table"] is None: sys.exit(1)

def run_line(words, text):
    if words[:2] == ["flush", "set"]:
        need(); st["sets"][words[4]] = []
    elif words[:2] == ["add", "element"]:
        need(); s = st["sets"].setdefault(words[4], [])
        for e in elems(text):
            if e not in s: s.append(e)
    elif words[:2] == ["delete", "element"]:
        need(); s = st["sets"].get(words[4], []); gone = elems(text)
        if not any(e in s for e in gone): sys.exit(1)
        st["sets"][words[4]] = [e for e in s if e not in gone]

a = sys.argv[1:]
if a[:1] == ["-f"]:
    text = sys.stdin.read() if a[1] == "-" else open(a[1], encoding="utf-8").read()
    if re.search(r"^\s*table\s+inet\s+matchwatch\s*\{", text, re.M):
        st = {"table": text, "sets": {n: [] for n in re.findall(r"^\s*set\s+(\w+)\s*\{", text, re.M)}}
    else:
        for line in text.split("\n"):
            w = line.split()
            if w: run_line(w, line)
    save()
elif a[:2] == ["list", "table"]:
    need(); sys.stdout.write(st["table"])
elif a[:2] == ["list", "chain"]:
    need(); hits = 0
    hf = os.path.join(base, "awayp.hits")
    if os.path.exists(hf): hits = int(open(hf).read().strip() or 0)
    for line in st["table"].split("\n"):
        if "@" in line or "chain" in line:
            print(line.replace("counter drop", "counter packets %d bytes %d drop" % (hits if "@awayp" in line else 0, 0)))
elif a[:2] == ["delete", "table"]:
    need(); st = {"table": None, "sets": {}}; save()
elif a[:2] == ["get", "element"]:
    need(); want = elems(" ".join(a[5:]))
    sys.exit(0 if want and all(any(covers(e, x) for e in st["sets"].get(a[4], [])) for x in want) else 1)
elif a[:2] in (["add", "element"], ["delete", "element"], ["flush", "set"]):
    run_line(a, " ".join(a)); save()
elif a[:1] == ["list"]:
    sys.exit(1)
