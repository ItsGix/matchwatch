# matchwatch analysis engine
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 ItsGix and the MatchWatch contributors
# Reads "tcpdump -tt -n -q -l" lines for UDP traffic seen on the LAN side,
# plus "TICK" heartbeat lines, and judges each game session.
#
# Works on packet TIMING and SIZE only. Game traffic is encrypted and is never
# decoded, modified, delayed or injected.
#
# Variables (-v): SELF RUN DATA WIN MINDN MINUP WANDEV WARNSCORE
#                 AUTOBLOCK ABSCORE ABMATCHES REPLAY PROBESUM

function abs(x) { return x < 0 ? -x : x }
function clamp(x, lo, hi) { return x < lo ? lo : (x > hi ? hi : x) }
function r1(x) { return int(x * 10 + 0.5) / 10 }
function r2(x) { return int(x * 100 + 0.5) / 100 }
function num(x) { return (x == "" || x == "-") ? "-" : x }
function grade(s) {
	if (s == "-") return "n/a"
	if (s >= 85) return "Excellent"
	if (s >= 70) return "Good"
	if (s >= 50) return "Fair"
	return "Poor"
}
# Why a score is what it is: every deduction is noted as it is made, and the largest (with the next,
# when that one cost two points or more) becomes one short line shown under the score.
function why_add(pts, text) { if (pts >= 0.5) { WN++; WP[WN] = pts; WT[WN] = text } }
function why_out(score, none,    i, a, b, t) {
	a = 0; b = 0
	for (i = 1; i <= WN; i++) if (!a || WP[i] > WP[a]) a = i
	for (i = 1; i <= WN; i++) if (i != a && WP[i] >= 2 && (!b || WP[i] > WP[b])) b = i
	t = a ? WT[a] (b ? "; " tolower(substr(WT[b], 1, 1)) substr(WT[b], 2) : "") : "Nothing to fault"
	WN = 0
	return (score == "-") ? none : t
}
function plural(n, word) { return n " " word (n == 1 ? "" : "s") }
function clean(s) { gsub(/[\t\r\n"\\]/, " ", s); return s }
function priv(a, b) {
	return (a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) || (a == 169 && b == 254))
}
function read_num(file,   v) {
	v = 0
	if ((getline v < file) <= 0) v = 0
	close(file)
	return v + 0
}
function pfx(ip,   q) { split(ip, q, "."); return q[1] "." q[2] "." q[3] }
function fmtdur(s,   m) { s = int(s); m = int(s / 60); return m "m " (s - m * 60) "s" }

BEGIN {
	if (WIN == "") WIN = 5
	if (MINDN == "") MINDN = 15
	if (MINUP == "") MINUP = 8
	if (WARNSCORE == "") WARNSCORE = 55
	if (ABSCORE == "") ABSCORE = 45
	if (ABMATCHES == "") ABMATCHES = 2
	if (MARKS == "" && RUN != "" && !REPLAY) MARKS = RUN "/marks"
	if (PCSCORE == "") PCSCORE = 1
	PCSCORE += 0
	WIN += 0; MINDN += 0; MINUP += 0; AUTOBLOCK += 0; REPLAY += 0
	QUALIFY = 8; ENDIDLE = 10; DROPIDLE = 30; TL = 120; MAXFLOWS = 200; RW = 7; SNV = 28; SNK = 24
	HIST = DATA "/sessions.tsv"
	if (GEOF == "") GEOF = DATA "/geo.cache"
	STAYF = DATA "/stay"; PINGF = DATA "/pingrange"; EARLYS = 30; LHOLD = 3; SWEEPN = 4; LQ_n = 0; SW_t = 0; NKN = 0
	while ((getline line < HIST) > 0) {
		n = split(line, c, "\t")
		if (n >= 6) { if (c[6] + 0 >= 1024) KPORT[c[6]] = 1; K24[pfx(c[5])] = 1 }
		if (n >= 37 && c[37] == 1 && c[36] != "-") { REP_n[c[5]]++; REP_sum[c[5]] += c[36]; p24 = pfx(c[5]); R24_n[p24]++; R24_sum[p24] += c[36] }
	}
	close(HIST)
	cursec = 0; NFLOW = 0; SIDN = 0; FTMAX = 5400
	reload_games()
	# how many counted matches of each game are on file, by the label the history gives it (no lookups here)
	while ((getline line < HIST) > 0) { n = split(line, c, "\t"); if (n >= 37 && c[37] == 1) GN[histname(c[6], tolower(c[9] " " c[10]))]++ }
	close(HIST)
	DD = (DETAILDIR != "") ? DETAILDIR : DATA "/matches"
}

# ---------------------------------------------------------------- input

$1 == "TICK" {
	now = ($2 != "") ? $2 + 0 : systime()
	# packets are delivered slightly behind real time, so trail by 2 s
	advance(now - 2)
	if (!REPLAY) { read_marks(); wan_sample(); write_status(now) }
	# names can change while running (the Tools page, matchwatch game name), so look again now and then
	if (TICKS % 5 == 0) filt_read()
	if (++TICKS % 20 == 0) { reload_games(); pb_read(); if (!REPLAY) { write_skipped(now); wan_find() } }
	# an address not seen for an hour is asked about again if it comes back (the answer is kept on the router)
	if (TICKS % 600 == 0) {
		for (pi in HOSTASK) if (now - HOSTASK[pi] > 3600) delete HOSTASK[pi]
		for (pi in LOB_t) if (now - LOB_t[pi] > 3600) delete LOB_t[pi]
	}
	if (HOLDF != "") load_hold()
	next
}

$1 == "MARK" { PEND[++PENDN] = $2 + 0; next }

# a ping result, for replays: PING far|near|lan <second> <ms, or x for no answer>
$1 == "PING" { for (f in F_seen) if (F_active[f]) ping_in(f, $2, $3 + 0, $4); next }

$2 == "IP" && $4 == ">" {
	if (index($0, "UDP, length") == 0) next
	t = $1 + 0
	len = $NF + 0
	src = $3; dst = $5
	sub(/:$/, "", dst)
	if (split(src, a, ".") != 5 || split(dst, b, ".") != 5) next
	if (a[1] >= 224 || b[1] >= 224) next
	sp = priv(a[1] + 0, a[2] + 0); dp = priv(b[1] + 0, b[2] + 0)
	if (sp && !dp) {
		dir = "U"
		lip = a[1] "." a[2] "." a[3] "." a[4]; lport = a[5]
		rip = b[1] "." b[2] "." b[3] "." b[4]; rport = b[5]
	} else if (dp && !sp) {
		dir = "D"
		lip = b[1] "." b[2] "." b[3] "." b[4]; lport = b[5]
		rip = a[1] "." a[2] "." a[3] "." a[4]; rport = a[5]
	} else next
	advance(int(t))
	if (NHP > 0) hold_seen(dir, rip, rport)
	f = lip ":" lport ">" rip ":" rport
	# One match, even when the game moves it (0.44.0). Call of Duty was seen going from one address to
	# another on the same two ports in the middle of a match and carrying on: a second route to the same
	# match. Each used to become a match of its own, too short to count. While a session runs, ST_cur is the
	# address it is on. Eight packets in a row from another address on the same ports, with none from that
	# one, and the session carries on there. The few packets the other route sends meanwhile are left out
	# of the session they would otherwise disturb.
	tk = lip ":" lport ">" rport
	if (tk in ST_f) {
		sf = ST_f[tk]
		if (!(sf in F_seen) || !F_active[sf]) { delete ST_f[tk]; delete ST_cur[tk]; delete ST_n[tk]; delete ST_c[tk]; delete ST_t[tk] }
		else if (rip == ST_cur[tk]) { if (dir == "D") ST_n[tk] = 0; f = sf }
		else if (f != sf && (f in F_seen) && F_active[f]) { }      # a session of its own on the same ports: leave both be
		else if (F_moved[sf] >= 6) { if (f == sf) next }  # see below: not a match that moved
		else if (dir == "D" && st_count(tk, rip, t) >= 8) {
			if (f != sf && (f in F_seen)) drop_flow(f)
			ST_cur[tk] = rip; ST_n[tk] = 0; delete ST_c[tk]; F_moved[sf]++; F_movet[sf] = t; f = sf
			# the eight packets it took to be sure are not a freeze: measure gaps afresh from here
			delete P_last[sf SUBSEP "D"]; delete P_last[sf SUBSEP "U"]
			print "MOVED " F_sid[sf] " to " rip
		} else if (f == sf) next
	}
	if (!(f in F_seen)) {
		if (kindof(rport, rip) == "voice") { skip_note(rip, rport, t); next }
		if (voicepending(rport, rip)) next
		if (quiet(rip, rport)) { skip_note(rip, rport, t); if ((rip ":" rport) in SK_n) SK_why[rip ":" rport] = "repeat"; next }
		if (NFLOW >= MAXFLOWS) next
		F_seen[f] = 1; NFLOW++
		F_lip[f] = lip; F_lport[f] = lport; F_rip[f] = rip; F_rport[f] = rport
		F_first[f] = t; F_pk[f] = 0; F_good[f] = 0; F_idle[f] = 0; F_active[f] = 0; F_wsec[f] = 0
	}
	packet(f, dir, t, len)
	next
}

END {
	if (REPLAY) {
		if (FCH > 0) print "FILTER refused " (FN_no + 0) " let in " (FN_ok + 0) ((FN_ok == 0 && FN_no > 0) ? " STUCK " FN_game : "")
		lobby_flush(cursec + 100)
		for (f in F_seen) if (F_active[f]) {
			window_end(f, "D"); window_end(f, "U")
			session_end(f, cursec)
		}
	}
}

# ---------------------------------------------------------------- packets

function packet(f, d, t, len,    k, gap, thr, n, avg) {
	k = f SUBSEP d
	F_pk[f]++; F_last[f] = t
	Q_cnt[k]++
	S_bytes[k] += len; S_pk[k]++
	WB[k] += len; WC[k]++
	if (FCH > 0) filt_seen(f, d, k, t)
	if (!F_lobby[f] && F_pk[f] >= 4 && F_pk[f] % 4 == 0) lobby_check(f)
	if (F_pk[f] == 20 && !F_warned[f]) early_check(f)
	if (!(k in P_last)) { P_last[k] = t; P_tick[k] = t; return }
	gap = (t - P_last[k]) * 1000
	P_last[k] = t
	if (gap > Q_max[k]) Q_max[k] = gap
	# packets that arrive almost together belong to the same update ("tick")
	thr = (P_nom[k] > 0) ? P_nom[k] * 0.25 : 1.0
	if (thr > 3) thr = 3
	if (thr < 0.3) thr = 0.3
	if (gap < thr) { n = W_n[k] + 0; W_tg[k, n]++; W_tight[k]++; return }
	n = ++W_n[k]
	W_iv[k, n] = (t - P_tick[k]) * 1000
	P_tick[k] = t
}

function early_check(f,    ip, avg, p) {
	F_warned[f] = 1
	ip = F_rip[f]
	if (!(ip in REP_n) || REP_n[ip] < 1) {
		p = pfx(ip)
		if ((p in R24_n) && R24_n[p] >= 2 && R24_sum[p] / R24_n[p] < WARNSCORE) {
			print "WARN bad neighbourhood " ip
			if (!REPLAY) system(SELF " _notify 'New server, but its neighbours rate " int(R24_sum[p] / R24_n[p]) "/100 over " R24_n[p] " matches.' &")
		}
		return
	}
	avg = REP_sum[ip] / REP_n[ip]
	if (avg < WARNSCORE) {
		print "WARN known bad server " ip " (rating " int(avg) " over " REP_n[ip] " matches)"
		if (!REPLAY) system(SELF " _notify 'Poor server: rated " int(avg) "/100 over " REP_n[ip] " matches.' &")
	}
}

# Labels: name|ports|kind|hosts, your own (games.local) before the built-in list, first match wins.
# A port alone often cannot tell two games apart, or a game from voice chat, so a label may also name
# the company that hosts its servers (hosts: words looked for in the server's isp, org and AS name).
# Such a label only matches once the host is known, and the lookup takes a second or two; until then
# the stream falls through to whatever label comes next.
# kindof() answers "game", "voice", "relay" or "" (nobody has named it). A relay is a game's own helper
# server: it is tracked and named like the game, so a match on one would be recorded, but it is not "a game"
# to anything that turns servers away. The owner set a ping range of 15 to 40 ms, Call of Duty's relay near
# them answered in 3, was turned away with the game servers, and the game sat on "connecting to relay".
#   game   tracked, and the only kind ever alerted on, turned away or blocked automatically
#   voice  not tracked at all: voice chat is not a match, and must never be cut off
#   ""     tracked and rated, but left alone until it has a name
function load_games(file,    l, g, k, a, i, r) {
	if (file == "") return
	while ((getline l < file) > 0) {
		if (l ~ /^#/ || l == "") continue
		split(l, g, "|"); k = split(g[2], a, ",")
		for (i = 1; i <= k; i++) {
			NGP++
			if (a[i] ~ /-/) { split(a[i], r, "-"); GP_lo[NGP] = r[1] + 0; GP_hi[NGP] = r[2] + 0 } else { GP_lo[NGP] = a[i] + 0; GP_hi[NGP] = a[i] + 0 }
			GP_kind[NGP] = (g[3] == "voice") ? "voice" : (g[3] == "relay") ? "relay" : "game"; GP_host[NGP] = tolower(g[4]); GP_name[NGP] = clean(g[1])
		}
	}
	close(file)
}
# Strict games. HOLDF lists the server ports being held (first line: a serial that changes whenever the
# verdicts were thrown away). The firewall drops the device's packets to such a port until the server has
# a verdict, so the engine asks for one the moment it sees a packet go out, and keeps asking, slowly, for
# as long as nothing comes back. A reply means the server is through and needs no more asking.
function load_hold(    l, a, n, ser) {
	n = 0; ser = ""
	while ((getline l < HOLDF) > 0) { if (l ~ /^#/) { ser = l; continue } if (split(l, a, " ") == 2) { n++; HP_lo[n] = a[1] + 0; HP_hi[n] = a[2] + 0 } }
	close(HOLDF)
	NHP = n
	if (ser != HOLD_ser || HO_c > 4000) { HOLD_ser = ser; HO_c = 0; split("", HO_ok); split("", HO_t); split("", HO_n) }
}
function hold_seen(dir, ip, port,    i, hit) {
	if (ip in HO_ok) return
	hit = 0
	for (i = 1; i <= NHP; i++) if (port + 0 >= HP_lo[i] && port + 0 <= HP_hi[i]) { hit = 1; break }
	if (!hit) return
	if (dir == "D") { HO_ok[ip] = 1; HO_c++; return }
	if ((ip in HO_t) && cursec - HO_t[ip] < (HO_n[ip] > 5 ? 60 : 4)) return
	if (!(ip in HO_t)) HO_c++
	HO_t[ip] = cursec; HO_n[ip]++
	if (!REPLAY) system(SELF " _hold " ip " " (port + 0) " >/dev/null 2>&1 &")
	else print "HOLD " ip ":" port
}
function reload_games() { NGP = 0; load_games(GAMESL); load_games(GAMES) }
# who hosts this server: "isp org as" in lower case, or "" while that is not known
function hostinfo(ip,    l, c) {
	if (ip in HOST) return HOST[ip]
	if (GEOF == "") return ""
	# not known yet: ask once, then watch the lookup cache for half a minute
	if (!(ip in HOSTASK)) { HOSTASK[ip] = cursec; GEO_read = -1; if (!REPLAY) system(SELF " _geo " ip " >/dev/null 2>&1 &") }
	if (cursec - HOSTASK[ip] > 30 || cursec == GEO_read) return ""
	GEO_read = cursec
	while ((getline l < GEOF) > 0) if (split(l, c, "\t") >= 9) HOST[c[1]] = tolower(c[7] " " c[8] " " c[9])
	close(GEOF)
	return (ip in HOST) ? HOST[ip] : ""
}
function hostmatch(words, info,    w, n, i) {
	if (info == "") return 0
	n = split(words, w, ",")
	for (i = 1; i <= n; i++) if (w[i] != "" && index(info, w[i]) > 0) return 1
	return 0
}
function kindof(port, ip,    i) {
	for (i = 1; i <= NGP; i++) {
		if (port + 0 < GP_lo[i] || port + 0 > GP_hi[i]) continue
		if (GP_host[i] != "" && !hostmatch(GP_host[i], hostinfo(ip))) continue
		return GP_kind[i]
	}
	return ""
}
function isgame(port, ip) { return kindof(port, ip) == "game" }
# the name of the game this server is labelled as, for the Live page; nothing for voice or an unnamed port
function gamename(port, ip,    i) {
	for (i = 1; i <= NGP; i++) {
		if (port + 0 < GP_lo[i] || port + 0 > GP_hi[i]) continue
		if (GP_host[i] != "" && !hostmatch(GP_host[i], hostinfo(ip))) continue
		return (GP_kind[i] != "voice") ? GP_name[i] : ""
	}
	return ""
}
function histname(port, info,    i) {
	for (i = 1; i <= NGP; i++) {
		if (port + 0 < GP_lo[i] || port + 0 > GP_hi[i]) continue
		if (GP_host[i] != "" && !hostmatch(GP_host[i], info)) continue
		return GP_name[i]
	}
	return "port " (port + 0)
}
# is this server a game by port AND host? That is as sure as MatchWatch gets without a match having been played there
function hostgame(port, ip,    i) {
	for (i = 1; i <= NGP; i++) {
		if (port + 0 < GP_lo[i] || port + 0 > GP_hi[i]) continue
		if (GP_host[i] != "" && !hostmatch(GP_host[i], hostinfo(ip))) continue
		return (GP_kind[i] == "game" && GP_host[i] != "")
	}
	return 0
}
# does any game label covering this port ask for a host? Then the answer may change once the server has been looked up
function hostpending(port, ip,    i) {
	if (ip in HOST) return 0
	for (i = 1; i <= NGP; i++) if (port + 0 >= GP_lo[i] && port + 0 <= GP_hi[i] && GP_host[i] != "" && GP_kind[i] != "voice") return 1
	return 0
}

# A voice label that goes by who hosts the server cannot answer until the server has been looked up, which
# takes a second or two. Starting to record in that moment recorded the call: the stream kept its place as
# an unnamed game for as long as it ran. So a new stream on such a port waits for the lookup, half a minute
# at most, before it is tracked. With lookups switched off there is nothing to wait for.
function voicepending(port, ip,    i) {
	if (GEOF == "" || (ip in HOST)) return 0
	if ((ip in HOSTASK) && cursec - HOSTASK[ip] > 30) return 0
	for (i = 1; i <= NGP; i++) if (port + 0 >= GP_lo[i] && port + 0 <= GP_hi[i] && GP_host[i] != "" && GP_kind[i] == "voice") return 1
	return 0
}
# A stream left alone as voice chat is still counted, so the Tools page can show what was skipped
# and the owner can say "that one is a game".
function skip_note(ip, port, t,    k) {
	k = ip ":" port
	if (!(k in SK_n)) { if (SKN >= 100) return; SKN++; SK_ip[k] = ip; SK_port[k] = port }
	SK_n[k]++; SK_last[k] = t
}
function write_skipped(now,    k, s, n, file) {
	s = "["
	for (k in SK_n) {
		if (now - SK_last[k] > 21600) { delete SK_n[k]; delete SK_last[k]; delete SK_ip[k]; delete SK_port[k]; delete SK_why[k]; SKN--; continue }
		if (SK_n[k] < 300 || n >= 12) continue          # a real stream, not a few stray packets
		s = s (n++ ? "," : "") "{\"ip\":\"" SK_ip[k] "\",\"port\":" SK_port[k] ",\"packets\":" SK_n[k] ",\"last\":" int(SK_last[k]) ",\"why\":\"" ((k in SK_why) ? SK_why[k] : "voice") "\"}"
	}
	file = RUN "/www/skipped.json"
	print s "]" > file; close(file)
}

# first packets to a server that looks like a game server: tell the player where they are headed.
# The port must be labelled as a game, so voice chat is left alone. Then one of two things must hold,
# because game port ranges are wide and plenty of other traffic (calls, peer-to-peer) uses ports inside
# them: the label also names who hosts the game and this server is theirs, or the port or address block
# has carried an earlier match. A game known by port and host is therefore judged from its first
# server; one known by port alone needs a match there first (or to be made strict).
# Who hosts a server takes a moment to look up, so while that is pending the check is put off, briefly.
function lobby_check(f,    ip) {
	ip = F_rip[f]
	if (F_pk[f] < 400 && hostpending(F_rport[f], ip)) { hostinfo(ip); return }
	F_lobby[f] = 1
	if (!isgame(F_rport[f], ip)) return
	if (!hostgame(F_rport[f], ip) && !((F_rport[f] in KPORT) || (pfx(ip) in K24))) {
		# left alone, but the owner is told if it turns out to be outside the places they stay on
		if (!((ip in LOB_t) && cursec - LOB_t[ip] < 120)) { LOB_t[ip] = cursec; lobby_queue(f, "unseen") }
		return
	}
	if ((ip in LOB_t) && cursec - LOB_t[ip] < 120) return
	LOB_t[ip] = cursec
	lobby_queue(f, "lobby")
}

# A game that asks every datacentre for its ping is not heading to any of them. Call of Duty does it
# every twenty minutes, in a match or out of one: about twenty servers around the world inside two
# seconds. Each used to be announced as "Heading to ...", measured, and the far ones sent to the phone.
# So a server waits here for LHOLD seconds first. SWEEPN or more different servers in that time is a
# sweep: one line in the log, nothing measured, nothing announced. Fewer, and each is announced as before.
# Staying somewhere cannot wait, sweep or not: a ping that gets no answer is how the game learns to look
# elsewhere, so that decision is asked for at once ("first") and only the telling waits ("tell").
# A game stuck on servers the filter refuses (0.48.8). Call of Duty chooses from pings it measured when it
# was opened, so a filter changed while it runs leaves it reaching for servers that are now refused, one
# after another, until it is restarted. Whether another game does the same is not known, so nothing is said
# by rule: this only counts what is seen. From the moment the places or the ping range change (their files
# are read every five ticks), each game server the device sends three packets to with no answer is counted
# once, and each one that answers is counted too. Several refused and none let in is a game that has not
# looked again; one answer and the count means nothing more, until the filter next changes.
function filt_read(    l, sig) {
	sig = ""
	while ((getline l < STAYF) > 0) sig = sig l "\n"; close(STAYF)
	sig = sig "|"
	while ((getline l < PINGF) > 0) sig = sig l "\n"; close(PINGF)
	if (FSIG_set && sig != FSIG) { FCH = cursec; FN_no = 0; FN_ok = 0; FN_last = 0; FN_game = ""; split("", FN_ip) }
	FSIG = sig; FSIG_set = 1
	if (sig == "|") FCH = 0          # nothing is filtered any more
}
function filt_seen(f, d, k, t,    ip) {
	ip = F_rip[f]
	if (d == "U" && S_pk[k] == 3 && S_pk[f SUBSEP "D"] + 0 == 0 && !(ip in FN_ip) && isgame(F_rport[f], ip)) {
		FN_ip[ip] = 1; FN_no++; FN_last = t; FN_game = gamename(F_rport[f], ip)
	} else if (d == "D" && S_pk[k] == 1 && isgame(F_rport[f], ip)) {
		if (ip in FN_ip) { delete FN_ip[ip]; FN_no-- }
		FN_ok++
	}
}
function staying(    l, r) {
	if (STAY_c == cursec) return STAY_is
	STAY_c = cursec; r = (getline l < STAYF); close(STAYF); STAY_is = (r > 0)
	# a ping range on its own turns servers away too
	if (!STAY_is) { r = (getline l < PINGF); close(PINGF); STAY_is = (r > 0) }
	return STAY_is
}
function lobby_queue(f, kind,    ip) {
	ip = F_rip[f]
	if (kind == "lobby" && staying()) {
		if (!REPLAY) system(SELF " _lobby " ip " " (F_rport[f] + 0) " " F_lip[f] " first >/dev/null 2>&1 &"); else print "FIRST " ip ":" F_rport[f]
	}
	if (SW_t > 0 && cursec - SW_t < 10) return          # a straggler from the sweep just counted
	LQ_n++; LQ_ip[LQ_n] = ip; LQ_port[LQ_n] = F_rport[f] + 0; LQ_lip[LQ_n] = F_lip[f]; LQ_kind[LQ_n] = kind; LQ_t[LQ_n] = cursec
}
function lobby_flush(sec,    i, file) {
	if (LQ_n == 0 || sec - LQ_t[1] < LHOLD) return
	if (LQ_n >= SWEEPN && sec - LQ_t[LQ_n] < 2 && sec - LQ_t[1] < 10) return          # still arriving
	if (LQ_n >= SWEEPN) {
		SW_t = sec
		print "SWEEP " LQ_n " servers, from " LQ_ip[1] ":" LQ_port[1]
		if (!REPLAY) {
			file = RUN "/sweep." int(sec)
			for (i = 1; i <= LQ_n; i++) print LQ_ip[i] " " LQ_port[i] > file
			close(file)
			system(SELF " _sweep " file " >/dev/null 2>&1 &")
		}
	} else for (i = 1; i <= LQ_n; i++) {
		if (LQ_kind[i] == "lobby") {
			print "LOBBY " LQ_ip[i] ":" LQ_port[i]
			if (!REPLAY) system(SELF " _lobby " LQ_ip[i] " " LQ_port[i] " " LQ_lip[i] " tell >/dev/null 2>&1 &")
		} else if (!REPLAY) system(SELF " _unseen " LQ_ip[i] " " LQ_port[i] " >/dev/null 2>&1 &")
		else print "UNSEEN " LQ_ip[i] ":" LQ_port[i]
	}
	LQ_n = 0
}

# A stream on a port nobody has named that keeps starting and stopping is not a match. Seen on the
# owner's router: video from a content network in eleven-second bursts, once a minute, each burst a new
# "match" with its own pings, route trace and line in the log. After two that were too short or not kept,
# that server and port are left alone for six hours, and listed under Tools as skipped. Naming the port
# ends it at once.
function strike(ip, port,    k) {
	k = ip ":" port
	if ((k in NK_n) && cursec - NK_t[k] > 21600) NK_n[k] = 0
	if (!(k in NK_n)) { if (NKN >= 300) { split("", NK_n); split("", NK_t); NKN = 0 } NKN++ }
	NK_n[k]++; NK_t[k] = cursec
	if (NK_n[k] == 2) {
		print "QUIET " k " for six hours"
		if (!REPLAY) system("logger -t matchwatch 'Leaving the stream on unnamed port " (port + 0) " alone for six hours: it keeps starting and stopping, which a match does not. If it is a game, name it under Tools, Games.'")
	}
	return NK_n[k]
}
function quiet(ip, port,    k) {
	k = ip ":" port
	if (!(k in NK_n) || NK_n[k] < 2) return 0
	if (cursec - NK_t[k] > 21600) { delete NK_n[k]; delete NK_t[k]; NKN--; return 0 }
	return kindof(port, ip) == ""
}

# ---------------------------------------------------------------- clock

function advance(sec,    guard) {
	if (cursec == 0) { cursec = sec; return }
	guard = 0
	while (cursec < sec && guard < 6) { cursec++; second_end(cursec); guard++ }
	if (cursec < sec) cursec = sec
}

# Started before the internet port was up: the service writes its name to wan.if once it is found.
# The owner asked for a feature that changes the outcome rather than explaining it afterwards. A match report
# arrives when the match is lost; this looks at the first half minute of steady traffic, which is usually the
# lobby or the warm-up, and speaks only when the server is already clearly rough, so there is time to back
# out. The lines are first guesses and deliberately high: a false alarm costs a good match.
function rough_early(f, kd,    all, lost, late, frz, bad, why) {
	lost = isgrid(kd) ? missing(kd) : 0
	all = S_ticks[kd] + lost
	lost = 100 * lost / all; late = 100 * S_late[kd] / all
	frz = S_frz[kd] + 0; bad = (S_win[kd] > 0) ? 100 * roughwin(kd) / S_win[kd] : 0
	why = ""
	if (lost >= 3) why = sprintf("about %.0f%% of updates seem to be missing", lost)
	if (late >= 8) why = why (why == "" ? "" : ", ") sprintf("%.0f%% of updates late", late)
	if (frz >= 2) why = why (why == "" ? "" : ", ") frz " freezes"
	if (why == "" && bad >= 50) why = "rough for half of its first half minute"
	if (why == "") return
	F_early[f] = 2; F_earlytxt[f] = why
	print "EARLY " F_sid[f] " " why
	if (!REPLAY) system(SELF " _early " F_rip[f] " '" why "' >/dev/null 2>&1 &")
}
function tnl(f,    n, cnt, start, j, i, o) { # the line's ping over the same seconds as tl_p
	n = F_tpn[f] + 0; cnt = (n < TL) ? n : TL; start = (n < TL) ? 0 : n % TL; o = ""
	for (j = 0; j < cnt; j++) { i = (start + j) % TL; o = o (j ? "," : "") (TN[f, i] + 0) }
	return o
}
function wan_find(    l, f) {
	if (WANDEV != "") return
	f = RUN "/wan.if"
	if ((getline l < f) > 0 && l ~ /^[A-Za-z0-9_.@-]+$/) { WANDEV = l; print "WAN " l }
	close(f)
}
function wan_sample(    rx, tx) {
	if (WANDEV == "") return
	rx = read_num("/sys/class/net/" WANDEV "/statistics/rx_bytes")
	tx = read_num("/sys/class/net/" WANDEV "/statistics/tx_bytes")
	if (W_prx > 0 && rx >= W_prx) { WAN_dn = (rx - W_prx) * 8 / 1000000; WAN_up = (tx - W_ptx) * 8 / 1000000 }
	W_prx = rx; W_ptx = tx
	for (f in F_seen) if (F_active[f]) {
		F_wsum[f] += WAN_dn; F_wn[f]++
		if (WAN_dn > F_wpk[f]) F_wpk[f] = WAN_dn
		if (WAN_up > F_wupk[f]) F_wupk[f] = WAN_up
	}
}

function second_end(sec,    f, kd, ku, dn, up, i, nd, ne, v, ne2) {
	nd = 0; ne = 0
	for (f in F_seen) {
		kd = f SUBSEP "D"; ku = f SUBSEP "U"
		dn = Q_cnt[kd] + 0; up = Q_cnt[ku] + 0
		# timeline: worst gap between packets in this second (ms)
		i = (F_tln[f] % TL); F_tln[f]++; F_tlsec[f] = sec
		v = Q_max[kd] + 0
		if (dn == 0 && (kd in P_last)) v = (sec - P_last[kd]) * 1000
		TL_d[f, i] = (v > 0) ? int(v * 10) / 10 : 0
		v = Q_max[ku] + 0
		if (up == 0 && (ku in P_last)) v = (sec - P_last[ku]) * 1000
		TL_u[f, i] = (v > 0) ? int(v * 10) / 10 : 0
		if (F_active[f] && FT_n[f] < FTMAX) { v = ++FT_n[f]; FT_d[f, v] = TL_d[f, i]; FT_u[f, v] = TL_u[f, i] }
		if (F_active[f] && B_slot[kd] > 0 && S_win[kd] >= 2) {
			v = B_slot[kd]; ne2 = (B_long[kd] >= 1.3 * v) ? B_long[kd] : v
			IMT[f, sec % 8] = sec; IM[f, sec % 8] = (up > 0 && TL_d[f, i] - ne2 >= ((v > 30) ? v : 30)) ? ((TL_d[f, i] >= 1000) ? 1 : TL_d[f, i] / 1000) : 0
		}
		# The pings that belong to a second have not all been read when it closes: a live match's own packets
		# close it at once, and a ping's answer (or the second of waiting that says there was none) is read up
		# to two ticks later. So each second is set beside its pings two seconds on.
		if (F_active[f] && IMT[f, (sec - 2) % 8] == sec - 2) ping_tally(f, sec - 2, IM[f, (sec - 2) % 8])
		Q_cnt[kd] = 0; Q_cnt[ku] = 0; Q_max[kd] = 0; Q_max[ku] = 0

		if (dn >= MINDN && up >= MINUP) { if (F_good[f] < 30) F_good[f]++ }
		else if (F_good[f] > 0) F_good[f]--
		if (dn + up == 0) F_idle[f]++; else F_idle[f] = 0

		if (!F_active[f] && F_good[f] >= QUALIFY) session_start(f, sec)
		# match mode waits for a stream on an unnamed port to pass the same test that gets it recorded
		if (F_unn[f] == 1 && F_active[f] && S_win[kd] * WIN >= 120) {
			F_unn[f] = 2
			if (isgrid(kd) ? (missing(kd) * 100 < 15 * (S_ticks[kd] + missing(kd))) : (roughwin(kd) * 100 < 30 * S_win[kd])) { if (!REPLAY) system(SELF " _mmtight >/dev/null 2>&1 &"); else print "MMTIGHT " F_sid[f] }
		}
		# early warning: half a minute into a game's stream, say so if it is already clearly rough
		if (F_active[f] && !F_early[f] && S_win[kd] * WIN >= EARLYS && S_ticks[kd] > 0) {
			F_early[f] = 1
			if (kindof(F_rport[f], F_rip[f]) == "game") rough_early(f, kd)
		}
		F_wsec[f]++
		if (F_wsec[f] >= WIN) { window_end(f, "D"); window_end(f, "U"); size_note(f); F_wsec[f] = 0; if (F_active[f]) { pause_off(f); snap(f) } }

		if (F_active[f] && F_idle[f] >= ENDIDLE) END_list[++ne] = f
		else if (!F_active[f] && F_idle[f] >= DROPIDLE) DROP_list[++nd] = f
	}
	process_marks(sec)
	lobby_flush(sec)
	for (i = 1; i <= ne; i++) { session_end(END_list[i], sec); drop_flow(END_list[i]) }
	for (i = 1; i <= nd; i++) drop_flow(DROP_list[i])
}

# The eight packets that carry a session to another address must all come from that one address, inside
# two seconds (0.47.3). Counted from any address and with no limit of time, a torrent download on the
# owner's PC became one "match" that hopped between twenty peers for as long as it ran: each time the peer
# it was on went quiet, the next eight packets from anyone carried it on. A game handing a match over sends
# its whole stream from the new address, eight packets in well under a second. A session that has already
# moved six times is left where it is (Call of Duty was seen to move two or three times).
function st_count(tk, rip, t) {
	if (ST_c[tk] != rip || t - ST_t[tk] > 2) { ST_c[tk] = rip; ST_t[tk] = t; ST_n[tk] = 0 }
	return ++ST_n[tk]
}

function drop_flow(f,    d, k, i, di, stk) {
	for (di = 1; di <= 2; di++) {
		d = (di == 1) ? "D" : "U"; k = f SUBSEP d
		for (i = 0; i <= W_n[k] + 0; i++) { delete W_iv[k, i]; delete W_tg[k, i] }
		for (i = 1; i <= S_rmax[k] + 0; i++) { delete S_rate[k, i]; delete S_slot[k, i] }
		S_rmax[k] = 0
		delete W_n[k]; delete W_tight[k]; delete P_last[k]; delete P_tick[k]; delete P_nom[k]; delete B_ref[k]; delete S_extra[k]
		delete B_tg[k]; delete B_age[k]; for (i = 0; i <= 40; i++) delete S_pb[k, i]
		delete C_n[k]; delete C_2[k]; delete C_d[k]; delete C_e[k]; delete S_c2b[k]; delete S_naive[k]; delete S_two[k]; delete S_grid[k]; delete S_cnt[k]; delete S_span[k]
		delete W_px[k]; delete U_run[k]; delete U_pg[k]; delete U_pf[k]; delete B_slot[k]; delete B_long[k]; delete S_hab[k]; delete O_ticks[k]; delete O_naive[k]; delete O_two[k]; delete S_crowd[k]
		delete PW_on[k]; delete PW_lost[k]; delete PW_two[k]; delete PW_late[k]; delete PW_dly[k]; delete PW_bad[k]; delete PW_c2b[k]; delete PW_stut[k]; delete PW_frz[k]; delete PW_n[k]; delete PW_dbl[k]; delete PW_ev[k]
		for (i = 0; i < RW; i++) { delete R_a[k, i]; delete R_g[k, i]; delete R_t[k, i] }
		delete B_tgm[k]
		delete R_n[k]
		delete Q_cnt[k]; delete Q_max[k]; delete S_bytes[k]; delete S_pk[k]
		delete S_ticks[k]; delete S_late[k]; delete S_dly[k]; delete S_gaps[k]
		delete S_frz[k]; delete S_stut[k]; delete S_dev[k]; delete S_devn[k]; delete S_win[k]; delete S_bad[k]
		delete S_worst[k]; delete S_rn[k]
		delete L_rate[k]; delete L_jit[k]; delete L_late[k]; delete L_lost[k]
	}
	for (i = 0; i < TL; i++) { delete TL_d[f, i]; delete TL_u[f, i]; delete TP[f, i] }
	delete F_ping[f]; delete F_tpn[f]; delete F_pavg[f]; delete F_tlsec[f]
	for (i = 1; i <= M_n[f] + 0; i++) { delete M_c[f, M_kind[f, i]]; delete M_t[f, i]; delete M_kind[f, i]; delete M_txt[f, i] }
	delete M_n[f]
	for (i = 1; i <= FT_n[f] + 0; i++) { delete FT_d[f, i]; delete FT_u[f, i] }
	for (i = 1; i <= FTP_n[f] + 0; i++) delete FT_p[f, i]
	delete FT_n[f]; delete FTP_n[f]; delete F_ft0[f]; delete F_lobby[f]; delete F_unn[f]
	delete F_early[f]; delete F_earlytxt[f]; delete F_near[f]; delete F_navg[f]
	for (i = 0; i < TL; i++) delete TN[f, i]
	stk = F_lip[f] ":" F_lport[f] ">" F_rport[f]
	if ((stk in ST_f) && ST_f[stk] == f) { delete ST_f[stk]; delete ST_cur[stk]; delete ST_n[stk]; delete ST_c[stk]; delete ST_t[stk] }
	delete F_moved[f]; delete F_pbn[f]; delete F_pbv[f]; delete F_pbc[f]; snap_wipe(f); blame_wipe(f); size_wipe(f); delete F_lanp[f]; delete W_dn[f]; delete WB[f SUBSEP "D"]; delete WC[f SUBSEP "D"]; delete WB[f SUBSEP "U"]; delete WC[f SUBSEP "U"]
	delete F_seen[f]; delete F_lip[f]; delete F_lport[f]; delete F_rip[f]; delete F_rport[f]
	delete F_first[f]; delete F_last[f]; delete F_pk[f]; delete F_good[f]; delete F_idle[f]
	delete F_active[f]; delete F_wsec[f]; delete F_tln[f]; delete F_sid[f]; delete F_warned[f]
	delete F_geo[f]; delete F_wsum[f]; delete F_wn[f]; delete F_wpk[f]; delete F_wupk[f]
	NFLOW--
}

# ---------------------------------------------------------------- marks

function read_marks(    line, n) {
	if (MARKS == "") return
	n = 0
	while ((getline line < MARKS) > 0) { n++; if (n > MARKN) { MARKN = n; PEND[++PENDN] = line + 0 } }
	close(MARKS)
}

function process_marks(sec,    i, f, tm) {
	for (i = PENDI + 1; i <= PENDN; i++) {
		tm = PEND[i]
		if (sec < tm + 2) break
		for (f in F_seen) if (F_active[f]) judge_mark(f, tm, sec)
		PENDI = i; delete PEND[i]
	}
}

# what was happening in the six seconds before the player pressed the button?
function judge_mark(f, tm, sec,    kd, ku, dn, s, off, idx, dv, uv, pv, late, mlate, mpause, mping, kind, txt, n, have) {
	kd = f SUBSEP "D"; ku = f SUBSEP "U"
	dn = P_nom[kd] + 0
	mlate = 0; mpause = 0; mping = -1; have = 0
	for (s = tm - 6; s <= tm + 1; s++) {
		off = F_tlsec[f] - s
		if (off >= 0 && off < TL && off < F_tln[f]) {
			idx = (F_tln[f] - 1 - off) % TL
			dv = TL_d[f, idx] + 0; uv = TL_u[f, idx] + 0; have = 1
			late = dv - dn
			if (late > mlate) mlate = late
			if (uv > mpause) mpause = uv
		}
		off = (sec + 2) - s
		if (off >= 0 && off < TL && off < F_tpn[f]) {
			idx = (F_tpn[f] - 1 - off) % TL
			pv = TP[f, idx] + 0
			if (pv > mping) mping = pv
		}
	}
	if (!have) return
	kind = ""; txt = ""
	if (dn > 0 && mlate > (dn > 30 ? dn : 30)) { kind = "server"; txt = sprintf("server updates stalled: one arrived %.0f ms late", mlate) }
	if (mping > 0 && F_pavg[f] > 0 && mping > F_pavg[f] * 1.5 + 5) {
		kind = (kind != "" ? kind "+" : "") "ping"
		txt = (txt != "" ? txt "; " : "") sprintf("ping jumped to %.0f ms (normally %.0f)", mping, F_pavg[f])
	}
	if (mpause > 100) {
		kind = (kind != "" ? kind "+" : "") "pc"
		txt = (txt != "" ? txt "; " : "") sprintf("your PC stopped sending for %.0f ms", mpause)
	}
	if (kind == "") { kind = "none"; txt = "nothing unusual on the network just before: more likely the game itself or your frame rate" }
	n = ++M_n[f]
	M_t[f, n] = tm; M_kind[f, n] = kind; M_txt[f, n] = txt
	M_c[f, kind]++
	print "MARK " F_rip[f] " " kind
}

# Whose fault, by when (0.50.0). The pings that run beside a match (to the server, to the provider's first
# hop, to the PC) were only ever summed up at the end: so much jitter, so much loss. A hop that answers
# pings lazily, or a firewall that rations them, then looked like a bad line whenever the server was bad,
# and a line with short spikes looked fine. What tells them apart is when: in the seconds the game's own
# updates stalled, were the pings slow or lost too, more than in the seconds they did not? Each second of a
# match is one or the other (a wait a game cannot hide, with the PC still sending, so not the game pausing),
# and each ping is good or bad (lost, or half as slow again as its own running average and at least 10 ms
# over; 15 for a router hop, 5 for the PC). At the end, blame() answers for one target: 1 its pings went
# wrong with the stream, 0 they did not, -1 too little to say.
function ping_in(f, kind, tick, val,    v, a, t, bad) {
	if (val == "") return
	v = (val == "x") ? -1 : val + 0
	a = PA[f, kind] + 0
	t = (kind == "lan") ? 5 : ((kind == "near") ? 15 : 10)
	if (v < 0 && a == 0) return             # it has never answered: silence from it says nothing
	bad = (v < 0 || (a > 0 && v > a + ((0.5 * a > t) ? 0.5 * a : t)))
	if (v >= 0) PA[f, kind] = (a > 0) ? a * 0.97 + v * 0.03 : v
	PRT[f, kind, tick % 8] = tick; PRB[f, kind, tick % 8] = bad
}
# (imp: 0 for a second with no stall, else how much of the second the stall took, which is how likely one
# ping a second was to meet it. The ticks either side are looked at too: an answer is read on the tick after
# it came, and a ping that got none is known a second later still.)
function ping_tally(f, sec, imp,    ki, kind, j, t, have, bad) {
	for (ki = 1; ki <= 3; ki++) {
		kind = (ki == 1) ? "far" : ((ki == 2) ? "near" : "lan")
		have = 0; bad = 0
		for (j = -1; j <= 1; j++) { t = sec + j; if (PRT[f, kind, t % 8] == t) { have = 1; if (PRB[f, kind, t % 8]) bad = 1 } }
		if (!have) continue
		if (imp > 0) { BI[f, kind]++; BIB[f, kind] += bad; BW[f, kind] += imp } else { BO[f, kind]++; BOB[f, kind] += bad }
	}
}
function blame(f, kind,    ni, nb, no, ob, pi, po) {
	ni = BI[f, kind] + 0; nb = BIB[f, kind] + 0; no = BO[f, kind] + 0; ob = BOB[f, kind] + 0
	if (ni < 5 || no < 20) return -1
	pi = nb / ni; po = ob / no
	if (nb >= 3 && pi >= 0.2 && pi >= 3 * po) return 1
	# Cleared only where the pings could have shown it: had this stretch of the path been at fault, the bad
	# pings in the stalled seconds would have been its usual share plus one for each stall a ping could meet
	# (BW). Four expected and under a third of them seen clears it. A stall of 150 ms meets one ping a second
	# about one time in six, so a handful of short stalls with clean pings clears nothing.
	pi = ni * po + BW[f, kind]
	if (pi >= 4 && nb <= 0.35 * pi) return 0
	return -1
}
function blame_wipe(f,    ki, kind, j) {
	for (ki = 1; ki <= 3; ki++) {
		kind = (ki == 1) ? "far" : ((ki == 2) ? "near" : "lan")
		delete BI[f, kind]; delete BIB[f, kind]; delete BO[f, kind]; delete BOB[f, kind]; delete BW[f, kind]; delete PA[f, kind]
		for (j = 0; j < 8; j++) { delete PRT[f, kind, j]; delete PRB[f, kind, j] }
	}
	for (j = 0; j < 8; j++) { delete IMT[f, j]; delete IM[f, j] }
}

# ---------------------------------------------------------------- windows

# The ping buffer rehearsal (0.41.0). A buffer on the router would hold every update back by a fixed time so
# that one arriving late can be passed on with less of a hold, and the game sees an even beat. Before any
# packet is held, this measures what such a buffer would have had to absorb: how late each update arrived,
# in 5 ms steps (the last step is 200 ms and over). An update that came on its own is late by however much its
# gap ran over the server's normal beat; updates that arrived together after a stall were held up on the way,
# and the one sent first is taken to have waited longest. Updates that never arrived are not here: nothing
# can buffer those.
# The ping buffer itself (0.42.0). The engine only says when: once a match's stream is running and its beat
# is known, and again if the beat or the owner's setting changes. Only for a server labelled a game, so the
# pings a game sends to choose a datacentre, relays and voice are never held.
function pb_read(    x) { PBW = ""; if ((getline x < (DATA "/pingbuffer")) > 0) PBW = x; close(DATA "/pingbuffer") }
function pb_ask(f, nom) {
	if (PBW == "" || PBW == "0") { F_pbn[f] = 0; F_pbv[f] = ""; return }
	# Once it is holding, the beat measured here is the buffer's own output, so it is only passed on again
	# when it has moved by more than the program can follow by itself (a lobby turning into a match).
	# It is asked again every minute all the same: the script may have declined (the buffer resting, or set
	# again by the owner to the same figure), and asking for a stream already held changes nothing.
	if (F_pbv[f] == PBW && F_pbn[f] > 0 && abs(nom - F_pbn[f]) / F_pbn[f] <= 0.3 && ++F_pbc[f] < 12) return
	F_pbc[f] = 0
	if (!isgame(F_rport[f], F_rip[f])) return
	F_pbn[f] = nom; F_pbv[f] = PBW
	if (REPLAY) print "PB " F_rip[f] ":" F_rport[f] " beat " nom
	else system(SELF " _pb " F_rip[f] " " (F_rport[f] + 0) " " F_lip[f] " " (F_lport[f] + 0) " " int(nom * 1000) " >/dev/null 2>&1 &")
}
function pb_add(k, l,    b) { if (l < 0) l = 0; b = int(l / 5); if (b > 40) b = 40; S_pb[k, b]++ }

# A square root without the maths library (some BusyBox builds have none).
function sqr(x,    r, i) { if (x <= 0) return 0; r = (x > 1) ? x : 1; for (i = 0; i < 40; i++) r = (r + x / r) / 2; return r }
# This window's intervals as a histogram (0.1 ms steps, the last at 300 ms), and a point on it.
function win_hist(k, n,    i, b) { split("", H); for (i = 1; i <= n; i++) { b = int(W_iv[k, i] * 10); if (b > 3000) b = 3000; H[b]++ } }
function win_q(n, q,    b, c, need) { need = n * q; c = 0; for (b = 0; b <= 3000; b++) if (b in H) { c += H[b]; if (c >= need) return (b + 0.5) / 10 } return 0 }
# The last few steady windows' typical interval and ordinary long interval; a stream is read against the
# middle of them, so one bad window cannot move what "normal" means.
function ring_put(k, a, g, t,    i) { i = R_n[k] % RW; R_a[k, i] = a; R_g[k, i] = g; R_t[k, i] = t; R_n[k]++ }
function ring_med(k, w,    n, i, j, v, A) {
	n = (R_n[k] < RW) ? R_n[k] : RW
	for (i = 1; i <= n; i++) A[i] = (w == 1) ? R_a[k, i - 1] : ((w == 2) ? R_g[k, i - 1] : R_t[k, i - 1])
	for (i = 2; i <= n; i++) { v = A[i]; for (j = i - 1; j >= 1 && A[j] > v; j--) A[j + 1] = A[j]; A[j + 1] = v }
	return A[int((n + 1) / 2)]
}

# A server's own empty slots, told from loss (0.50.0, replacing the rule of 0.48.4 that was all or nothing).
# Some servers leave a slot empty as a habit: the Rocket League servers seen send 59 updates a second on a
# clock of 65, so one slot in eleven is empty, at no fixed interval. What marks habit from loss is that the
# server never leaves two empty side by side: of 417 such gaps in one capture one was a double, where loss
# at that rate would make forty. Loss falls where it likes. So, per slot: with E the share of slots that
# are empty, part habit (h, never beside another) and part loss (p, anywhere), and D the share that begin
# two empty slots side by side, E = h + p and D = p (2h + p), which gives
#     h = sqrt(E^2 - D).
# All loss, and the doubles are as many as chance makes: h is 0. All habit, and there are none: h is E. A
# mix reads as a mix, where the old rule called everything loss the moment real loss appeared on such a
# server (3% lost read as 12.7%). Unless the doubles are plainly too few for chance, D is padded by twice
# its own uncertainty: with too little to go by, everything counts as loss, as before. Only side by side is counted, because that is
# all a habit can be relied on to avoid: a server may well skip, send once and skip again.
function habit(k,    n, e, v, dp) {        # the share of slots this server leaves empty by habit
	n = C_n[k] + C_e[k]
	if (C_n[k] + 0 < 50 || C_2[k] + 0 == 0) return 0
	e = C_e[k] / n
	# the padding is all there when the doubles could be chance's, gone when they are plainly too few (under
	# half of what chance would make; under a quarter where chance would make few), in proportion between
	dp = C_d[k] + 2 * sqr(C_d[k]) + 2
	v = e * e * n                          # what chance would make
	v = (dp / v - ((v >= 30) ? 0.5 : 0.25)) / 0.25
	dp = C_d[k] + clamp(v, 0, 1) * (dp - C_d[k])
	v = e * e - dp / n
	if (v <= 0) return 0
	v = sqr(v)
	return (v > e) ? e : v
}
function habitual(k) { return (C_e[k] > 0 && habit(k) * (C_n[k] + C_e[k]) >= 0.5 * C_e[k]) }
# The habit is judged over one stretch at one rate (O_ marks where the stretch began). When the rate changes
# the count starts again, and what was habit in the stretch that ended is settled (S_hab): a server that
# skipped slots through a lobby and none after it has not lost the lobby's.
function habit_now(k,    hh, t) {
	hh = habit(k) * ((S_ticks[k] - O_ticks[k]) + (S_naive[k] - O_naive[k]))
	t = S_two[k] - O_two[k]
	if (hh > t) hh = t
	return (hh > 0) ? hh : 0
}
function epoch_bank(k) {
	S_hab[k] += habit_now(k)
	if (habitual(k)) { S_bad[k] -= S_c2b[k]; if (S_bad[k] < 0) S_bad[k] = 0 }
	S_c2b[k] = 0
	O_ticks[k] = S_ticks[k]; O_naive[k] = S_naive[k]; O_two[k] = S_two[k]
	C_n[k] = 0; C_2[k] = 0; C_d[k] = 0; C_e[k] = 0
}
function missing(k,    hh) {                # empty slots that were not the server's habit
	hh = S_hab[k] + habit_now(k)
	return (S_naive[k] > hh) ? S_naive[k] - hh : 0
}
# Does this stream keep a beat at all? Missing updates can only be counted against one. A server that sends
# when it has something to say, or another player's machine sending as its frame rate allows, has gaps of
# any length, and counting the long ones as updates gone missing is what scored such streams 25 and 53 out
# of 100 with nothing wrong. Such a stream is judged on its waits alone. A beat shows in one of two ways:
# the intervals are even, or (on a rough line, where they are not) each interval's error is made good by
# the next, because a packet that arrives late on a clock leaves less time before the one after it. Where
# nothing keeps time, one interval says nothing about the next.
# (And a stream crowded with extra packets for half the match or more has too little left to count by.)
function isgrid(k) { return (S_win[k] >= 3) ? (S_grid[k] >= 0.4 * S_win[k] && S_crowd[k] < 0.5 * S_win[k]) : 1 }
function roughwin(k,    b) { b = S_bad[k] - (habitual(k) ? S_c2b[k] : 0); return (b > 0) ? b : 0 }

# Extra packets between a server's updates (0.47.2). A Call of Duty server in the United States sent, for
# ten or twenty seconds at a time, single small packets at any point of its 48 ms beat on top of the updates
# themselves, which went on arriving exactly on the beat. The window's median interval then fell to 24 ms,
# every ordinary 48 ms gap counted as an update gone missing, and a match with none missing scored 36 with
# "3.55% of updates went missing" as its largest deduction. So the beat of the last steady window is kept
# (B_ref), and a window that has more arrivals than that beat allows and is not steady at a beat of its own
# is read against the kept beat: an arrival is an update when it is the one nearest a whole beat after the
# update before it, and the rest are left out. A server that really changed its rate is steady at the new
# one, or fails the check at the end, and is judged as before.
# What is left out must not be the stream itself (0.47.3). A server that went from 20 updates a second in the
# lobby to a rough 60 in the match was read against the lobby's beat: every third packet was "the update",
# the rest "extras", and a match missing 4.5% of its updates scored 96. Two guards. Where the server's
# updates are more than one packet each (B_tg, from the steady window), what is left out must be mostly
# single packets, as the real extras were, which a faster stream of the same updates is not. Where updates
# are single packets there is nothing to tell them apart by, so the kept beat is only trusted for a minute
# (B_age, in windows) after the last steady window: extras come and go, a change of rate stays.
function extras_out(k, n, ref,    i, j, acc, a2, best, bacc, m, ok, tsum, all) {
	if (B_tg[k] < 0.5 && B_age[k] > 12) return n
	acc = 0; m = 0; ok = 0; tsum = 0; all = 0
	for (i = 1; i <= n; i++) {
		all += W_tg[k, i]
		acc += W_iv[k, i]
		if (acc < 0.75 * ref) continue
		best = i; bacc = acc
		if (acc <= 1.25 * ref) {
			a2 = acc
			for (j = i + 1; j <= n && a2 + W_iv[k, j] <= 1.25 * ref; j++) {
				a2 += W_iv[k, j]
				if (abs(a2 - ref) < abs(bacc - ref)) { best = j; bacc = a2 }
			}
		}
		m++; X_iv[m] = bacc; X_tg[m] = W_tg[k, best] + 0; tsum += X_tg[m]
		if (abs(bacc - ref) <= 0.2 * ref) ok++
		i = best; acc = 0
	}
	if (m < 3 || ok < 0.8 * m) return n
	if (B_tg[k] >= 0.5 && n > m && (all - tsum) / (n - m) > 0.5 * tsum / m) return n
	for (i = 1; i <= n; i++) { delete W_iv[k, i]; delete W_tg[k, i] }
	for (i = 1; i <= m; i++) { W_iv[k, i] = X_iv[i]; W_tg[k, i] = X_tg[i] }
	W_tight[k] = tsum + W_tg[k, 0]
	return m
}

# The window's own slot is the mean of its ordinary intervals, not the commonest one: a line that passes
# packets on in ticks of its own (some wireless and satellite links do) turns a steady 60 a second into
# intervals of 10 and 20 ms, whose commonest is 20 and whose mean is the server's 16.7.
function win_slot(k, n, p50,    i, a, c) {
	a = 0; c = 0
	for (i = 1; i <= n; i++) if (W_iv[k, i] < 1.45 * p50) { a += W_iv[k, i]; c++ }
	return (c >= 0.5 * n) ? a / c : p50
}

# One window of one direction (0.50.0: rewritten). What changed, and why, in one place.
#
# A stream is read against its own normal, not against an ideal. The slot (b: the mean of a window's
# ordinary intervals) and the ordinary long interval (G: 95 in 100 are no longer) are the middle values of
# the last few windows, so a burst of loss, a pause or a spell of extra packets cannot redefine "normal",
# and a server whose normal is uneven (two interval lengths, a slot left empty now and then, a line that
# passes packets on in ticks of its own) is not marked down for it. A wait is how far an interval ran past G.
#
# What a game can hide is one update, or 30 ms, whichever is more (F). An update is late from half of that;
# stutters, freezes and jitter are judged in ms against it, where they used to be shares of the server's
# interval: the same line read 100 on a server sending 20 a second and 80 on one sending 128.
#
# A long interval followed by short ones is updates that came late, not updates gone missing: what is
# missing is the slots the stretch spans less the updates that arrived in it. And however the intervals
# fall, a window cannot be missing more updates than its length at its own slot has room for: extra packets
# between updates, which once read as a quarter of the updates gone missing, add arrivals and so can only
# lower that count.
#
# A change of rate is the slot and the long interval both moving the same way. That window is not scored
# (a wait that stands alone in it still is). When the server slowed, what the window before counted as
# missing, late or stuttering in a row is taken back: the change may have begun there.
#
# Whether a window is scored goes by the stream's rate, not by how much of it arrived: an outage used to
# take its own window under the line and so go uncounted. (A thin window counts only while the other side
# was still going: otherwise the stream has stopped, or the game has paused.)
function window_end(f, d,    k, n, n0, i, j, x, y, a, b, G, Gs, F, LT, lt, tol, thr, p50, p95, aw, own, span, late, lost, dly, gaps, frz, dev, devn, miss, rec, minr, live, trans, wworst, stut, hit, sn, fn, iso, pv, nx, e, s, m, m2, ong, oc, two, dbl, lw, lw2, base, cnt, crowd, sig, pj, lg, run, pg, pf, lc, lf, capm, sa, sb, sab, saa, np, px, beat, rough, c2, ev, q1, q3) {
	k = f SUBSEP d
	n = W_n[k] + 0; n0 = n
	GP[f, d] = 0; for (i = 1; i <= n; i++) if (W_iv[k, i] >= 500) { GP[f, d] = 1; break }
	minr = (d == "D") ? MINDN : MINUP
	p50 = 0; p95 = 0; aw = 0; span = 0; own = 0
	for (i = 1; i <= n; i++) span += W_iv[k, i]
	trans = 0; b = 0; G = 0
	if (R_n[k] > 0) { b = B_slot[k]; G = B_long[k] }
	if (n >= 3) {
		win_hist(k, n); p50 = win_q(n, 0.5); p95 = win_q(n, (d == "D") ? 0.95 : 0.97)
		for (i = 1; i <= n; i++) if (abs(W_iv[k, i] - p50) <= 0.2 * p50) own++
		own = own / n
		aw = (d == "D") ? win_slot(k, n, p50) : p50
		# A change of rate, looked for before the extras filter is tried: after a lobby at 20 a second, a
		# rough match at 60 has both its intervals shorter, which extra packets between updates never do
		# (they leave the long one where it was). Taken for extras, such a match once read as clean.
		if (b > 0) {
			if (d == "D") { if (abs(aw - b) > 0.2 * b && (p95 - G) * (aw - b) > 0 && abs(p95 - G) > 0.2 * G) trans = 1 }
			else if (aw > 2 * b || aw < b / 2) trans = 1
		}
		if (d == "D" && !trans && B_ref[k] > 0 && own < 0.8 && n > 1.08 * span / B_ref[k]) {
			n = extras_out(k, n, B_ref[k])
			if (n != n0) {
				S_extra[k] += n0 - n; win_hist(k, n); p50 = win_q(n, 0.5); p95 = win_q(n, 0.95); own = -1
				span = 0; for (i = 1; i <= n; i++) span += W_iv[k, i]
				aw = win_slot(k, n, p50)
			}
		}
	}
	if (trans) {
		if (d == "D") {
			if (aw > b && PW_on[k]) {
				S_naive[k] -= PW_lost[k]; S_two[k] -= PW_two[k]; S_late[k] -= PW_late[k]; S_dly[k] -= PW_dly[k]; S_bad[k] -= PW_bad[k]; S_c2b[k] -= PW_c2b[k]; S_stut[k] -= PW_stut[k]; S_frz[k] -= PW_frz[k]
				if (S_naive[k] < 0) S_naive[k] = 0; if (S_two[k] < 0) S_two[k] = 0; if (S_late[k] < 0) S_late[k] = 0; if (S_dly[k] < 0) S_dly[k] = 0
				if (S_bad[k] < 0) S_bad[k] = 0; if (S_c2b[k] < 0) S_c2b[k] = 0; if (S_stut[k] < 0) S_stut[k] = 0; if (S_frz[k] < 0) S_frz[k] = 0
				# and what it gave the habit test: slow updates read against the old slot look like doubles
				C_n[k] -= PW_n[k]; C_2[k] -= PW_two[k]; C_d[k] -= PW_dbl[k]; C_e[k] -= PW_ev[k]
				if (C_n[k] < 0) C_n[k] = 0; if (C_2[k] < 0) C_2[k] = 0; if (C_d[k] < 0) C_d[k] = 0; if (C_e[k] < 0) C_e[k] = 0
			}
			epoch_bank(k)
		}
		R_n[k] = 0; U_run[k] = 0; U_pg[k] = 0; U_pf[k] = 0
	}
	if (R_n[k] == 0) { b = aw; G = p95 }
	if (b > 0 && G < b) G = b
	# Where the long interval is a whole slot longer than the typical one, on a server that keeps a beat and
	# has no habit of leaving slots empty, it is loss that put it there: one update in twenty or more going
	# missing must not become what waits are measured from.
	if (d == "D" && b > 0 && G >= 1.75 * b && S_win[k] >= 3 && isgrid(k) && !habitual(k)) G = b
	PW_on[k] = 0
	L_rate[k] = (span > 0) ? 1000 * n / span : 0
	L_jit[k] = "-"; L_late[k] = "-"; L_lost[k] = "-"
	live = (b > 0 && n >= 1 && 1000 / b >= minr)
	# A window with little in it is scored when the other side was still going at its usual rate: that is
	# an outage, or heavy loss. With both sides thin the stream has stopped, or the game has paused.
	if (live && n < minr * WIN) {
		if (d == "D") { y = B_slot[f SUBSEP "U"] + 0; live = (y > 0 && W_n[f SUBSEP "U"] >= 0.5 * WIN * 1000 / y) }
		else { y = B_slot[f SUBSEP "D"] + 0; live = (y > 0 && W_dn[f] >= 0.5 * WIN * 1000 / y) }
	}
	if (d == "D") W_dn[f] = n0
	crowd = 0
	if (live) {
		F = (b > 30) ? b : 30; LT = F / 2
		tol = 0.2 * b
		Gs = (G >= 1.3 * b) ? G : b
		thr = 1.75 * b
		late = 0; lost = 0; dly = 0; gaps = 0; frz = 0; stut = 0; hit = 0; sn = 0; fn = 0; dev = 0; devn = 0; wworst = 0; ong = 0; two = 0; dbl = 0; ev = 0; lw = 0; beat = 0; rough = 0; c2 = 0
		# more arrivals than the beat allows: extra packets between updates, whose spacing says nothing of jitter
		crowd = (n > 1.15 * span / b)
		if (d == "D") {
			# (or one in seven of its intervals is under half a slot: on a beat, even a rough one, few are)
			cnt = 0; for (i = 1; i <= n; i++) if (W_iv[k, i] < 0.5 * b) cnt++
			if (cnt >= 0.15 * n) crowd = 1
			base = W_tight[k] / n; base = (base > 0.2) ? int(base + 0.999) : 0
			sa = 0; sb = 0; sab = 0; saa = 0; np = 0; px = ""
			q1 = 0; q3 = 0
			if (p50 > 0) {
				q1 = win_q(n, 0.25); q3 = win_q(n, 0.75)
				if (q3 - q1 > 0.2 * p50) {
					y = (q1 + q3) / 2; a = 0.25 * (q3 - q1); cnt = 0
					for (i = 1; i <= n; i++) if (abs(W_iv[k, i] - y) <= a) cnt++
					if (cnt >= 0.05 * n) q1 = 0
				} else q1 = 0
			}
			for (i = 1; i <= n; i++) {
				x = W_iv[k, i]; e = x - G; s = x / b
				m = int(s + 0.5); if (m < 1) m = 1
				oc = (s >= 0.5 && abs(x - m * b) <= tol); if (oc) ong++
				if (x < thr) {
					if (e >= LT) late++
					if (!crowd) {
						if (q1 > 0) { y = abs(x - q1); if (abs(x - q3) < y) y = abs(x - q3) }
						else { y = abs(x - b); if (G >= 1.3 * b && abs(x - G) < y) y = abs(x - G) }
						dev += y; devn++
					}
					# does one interval's error come back in the next? (see isgrid)
					if (px != "") { sa += px; sb += x; sab += px * x; saa += px * px; np++ }
					px = x
					if (!trans) pb_add(k, x - b)
					continue
				}
				px = ""
				pv = (i > 1) ? W_iv[k, i - 1] : W_px[k] + 0
				# a long interval: an update lost, or held up on the way
				rec = W_tg[k, i] - base; if (rec < 0) rec = 0
				cnt = 0
				if (rec == 0 && i < n && W_iv[k, i + 1] < 0.6 * b) {
					# short ones after it: they came late, together. Missing is the slots the stretch spans
					# less the updates that arrived in it.
					y = x
					for (j = i + 1; j <= n && cnt < 30 && W_iv[k, j] < 0.6 * b; j++) { y += W_iv[k, j]; cnt++ }
					m2 = int(y / b + 0.5)
					miss = m2 - 1 - cnt; if (miss < 0) miss = 0
					a = x
					for (pj = 1; pj <= cnt + 1; pj++) {
						lt = a - (miss + pj) * b
						if (lt >= LT && e >= LT) late++
						if (!trans) pb_add(k, lt)
						if (pj <= cnt) a += W_iv[k, i + pj]
					}
					if (abs(y - m2 * b) <= tol) ong += cnt + 1 - oc
				} else if (rec > 0) {
					# a clump after the gap: packets held up and let go together
					miss = int(s) - 1; if (miss < 1) miss = 1
					if (rec > miss) rec = miss
					for (pj = 1; pj <= rec; pj++) { if (x - pj * b >= LT && e >= LT) dly++; if (!trans) pb_add(k, x - pj * b) }
					miss -= rec
				} else miss = m - 1
				nx = (i + cnt < n) ? W_iv[k, i + cnt + 1] : 0
				i += cnt
				gaps++; lost += miss
				# what the habit test goes by: one-slot gaps, and how often two empty slots come side by side
				if (miss == 1 && s < 2.5) two++
				if (miss >= 1) { dbl += (miss > 3) ? 2 : miss - 1; ev += (miss > 3) ? 3 : miss }
				# a wait with another as long beside it may be the server sending slowly, not stalling
				iso = !(pv >= 0.5 * x || nx >= 0.5 * x)
				e = x - Gs
				if (e >= 1.25 * F) hit++
				if (e >= 48 && e >= 1.75 * b) { stut++; if (!iso) sn++ }
				if (e >= 95 && e >= 1.75 * b) { frz++; if (!iso) fn++ }
				if (x > wworst) wworst = x
			}
			W_px[k] = W_iv[k, n]
			# No more can be missing than the window has room for at its own slot. Updates that arrived
			# bunched in an unsteady window were counted as one arrival, and here are counted singly (beyond
			# what this server's updates ordinarily carry: one in ten of them being two packets is not a bunch).
			cnt = 0
			if (own >= 0 && own < 0.8) { cnt = int(W_tight[k] - B_tgm[k] * n - 2 * sqr(B_tgm[k] * n) - 1); if (cnt < 0) cnt = 0 }
			capm = crowd ? 0 : int(span / ((aw > 0) ? aw : b) + 0.5) - n - cnt
			if (capm < 0) capm = 0
			capm += 1 + int(0.004 * n)
			if (lost > capm) { if (lost > 2 * capm) { two = 0; dbl = 0; ev = 0 } lost = capm; if (two > lost) two = lost; if (ev > lost) ev = lost }
			lw = lost - habit(k) * (n + lost); if (lw < 0) lw = 0
			# a beat shows in the intervals being even, or in each one's error being made good by the next
			beat = (ong >= 0.8 * n)
			if (!beat && np >= 8) { y = saa / np - (sa / np) * (sa / np); if (y > 0 && sab / np - (sa / np) * (sb / np) <= -0.25 * y) beat = 1 }
			# with no beat in this window nothing in it is called missing
			if (!beat) lw = 0
		} else {
			# The PC. A pause is a long interval, or two with a packet between. Three and more in a row are the
			# game sending slowly (watching, dead, a menu), which is not the PC stopping, and what the first two
			# were counted for is taken back. A client whose ordinary long interval is long already (a keepalive
			# between inputs) has G to say so.
			run = U_run[k] + 0; pg = U_pg[k] + 0; pf = U_pf[k] + 0; lc = 0; lf = 0
			for (i = 1; i <= n; i++) {
				x = W_iv[k, i]
				lg = (x - G >= 50 && x > 3 * b)
				if (lg) {
					run++
					if (run <= 2) { gaps++; lc++; if (x - G >= 100) { frz++; lf++ } if (x > wworst) wworst = x }
					else if (run == 3) {
						gaps -= lc; frz -= lf; lc = 0; lf = 0
						if (pg > 0) { S_gaps[k] -= pg; S_frz[k] -= pf; if (S_gaps[k] < 0) S_gaps[k] = 0; if (S_frz[k] < 0) S_frz[k] = 0; pg = 0; pf = 0 }
					}
				} else {
					run = 0; lc = 0; lf = 0; pg = 0; pf = 0
					if (x < 1.75 * b) { dev += abs(x - b); devn++ }
				}
			}
			if (trans) { U_run[k] = 0; U_pg[k] = 0; U_pf[k] = 0 }
			else { U_run[k] = run; U_pg[k] = (run >= 1 && run <= 2) ? pg + lc : 0; U_pf[k] = (run >= 1 && run <= 2) ? pf + lf : 0 }
		}
		L_jit[k] = (devn > 0) ? dev / devn : 0
		L_late[k] = 100 * (late + dly) / (n + lw)
		L_lost[k] = (d == "D" && !beat) ? "-" : 100 * lw / (n + lw)
		# a wait that stands alone is a freeze whatever the rate: counted even in a window where the rate changed
		if (trans && d == "D" && F_active[f]) { S_frz[k] += frz - fn; S_stut[k] += stut - sn; if (stut - sn > 0 && wworst > S_worst[k]) S_worst[k] = wworst }
		if (!trans) {
			S_ticks[k] += n; S_late[k] += late; S_naive[k] += lost; S_two[k] += two; S_dly[k] += dly
			S_gaps[k] += gaps; S_frz[k] += frz; S_stut[k] += stut; S_dev[k] += dev; S_devn[k] += devn
			S_win[k]++; S_cnt[k] += n; S_span[k] += span
			if (wworst > S_worst[k]) S_worst[k] = wworst
			if (d == "D") {
				if (beat) S_grid[k]++
				C_n[k] += n; C_2[k] += two; C_d[k] += dbl; C_e[k] += ev
				# rough: a stutter, a wait a game is unlikely to hide, or one update in twenty late or missing.
				# A window rough only for its one-slot gaps is noted apart, and taken back if those turn out to
				# be the server's habit.
				if (stut > 0 || hit > 0 || (late + lw + dly) / (n + lw) > 0.05) {
					S_bad[k]++; rough = 1
					lw2 = lw - two; if (lw2 < 0) lw2 = 0
					if (stut == 0 && hit == 0 && (late + lw2 + dly) / (n + lw2) <= 0.05) { S_c2b[k]++; c2 = 1 }
				}
				PW_on[k] = 1; PW_lost[k] = lost; PW_two[k] = two; PW_late[k] = late; PW_dly[k] = dly; PW_bad[k] = rough; PW_c2b[k] = c2; PW_stut[k] = sn; PW_frz[k] = fn; PW_n[k] = n; PW_dbl[k] = dbl; PW_ev[k] = ev
			}
			# (kept for a match only: a stream that never becomes one would add to these for ever)
			if (F_active[f] && S_rn[k] < 4000) {
				S_rate[k, ++S_rn[k]] = (span > 0) ? 1000 * n / span : 1000 / b; S_slot[k, S_rn[k]] = b
				if (S_rn[k] > S_rmax[k]) S_rmax[k] = S_rn[k]
			}
		}
	}
	if (b > 0) P_nom[k] = b
	if (aw > 0) {
		# Extra packets between a server's updates crowd a window and pull its typical interval down while
		# its long interval stays where it was. Such a window says nothing of what this stream's normal is,
		# however long the spell lasts; a real change of rate is steady at its new interval, or moves both.
		sig = (d == "D" && R_n[k] > 0 && !trans && own >= 0 && own < 0.8 && n > 1.15 * span / B_slot[k] && abs(p95 - B_long[k]) <= 0.2 * B_long[k])
		if (d == "D" && live && !trans && own >= 0 && crowd) S_crowd[k]++
		if (!sig) { ring_put(k, aw, p95, (n > 0) ? W_tight[k] / n : 0); B_slot[k] = ring_med(k, 1); B_long[k] = ring_med(k, 2); B_tgm[k] = ring_med(k, 3) }
	}
	if (d == "D") {
		if (own >= 0.8 && !trans && live) { B_ref[k] = p50; B_tg[k] = W_tight[k] / n; B_age[k] = 0 }
		else B_age[k]++
	}
	# not in a stream's first minute (a pre-game lobby lasts about forty seconds): a game in its lobby keeps other servers to hand, and holding the
	# one it is on makes that one look slower than the rest (seen: Call of Duty hopping between two every 15 s)
	if (d == "D" && F_active[f] && live && S_win[k] >= 12) pb_ask(f, b)
	for (i = 0; i <= n0; i++) { delete W_iv[k, i]; delete W_tg[k, i] }
	W_n[k] = 0; W_tight[k] = 0
}

function median_rate(k, slot,    n, i, j, v, A) {
	n = S_rn[k] + 0
	if (n == 0) return 0
	for (i = 1; i <= n; i++) A[i] = slot ? S_slot[k, i] : S_rate[k, i]
	for (i = 2; i <= n; i++) { v = A[i]; for (j = i - 1; j >= 1 && A[j] > v; j--) A[j + 1] = A[j]; A[j + 1] = v }
	return A[int((n + 1) / 2)]
}

# ---------------------------------------------------------------- sessions

function session_start(f, sec,    d, k, i, di) {
	F_active[f] = 1
	# Score only from the point steady traffic began. Games often exchange a few packets with the
	# server, wait (matchmaking, loading), then start the real stream; that wait is not a stutter.
	for (di = 1; di <= 2; di++) {
		d = (di == 1) ? "D" : "U"; k = f SUBSEP d
		for (i = 1; i <= S_rmax[k] + 0; i++) { delete S_rate[k, i]; delete S_slot[k, i] }
		S_rmax[k] = 0
		for (i = 0; i <= 40; i++) delete S_pb[k, i]
		S_rn[k] = 0; S_ticks[k] = 0; S_late[k] = 0; S_naive[k] = 0; S_two[k] = 0; S_dly[k] = 0; S_gaps[k] = 0
		S_frz[k] = 0; S_stut[k] = 0; S_dev[k] = 0; S_devn[k] = 0; S_win[k] = 0; S_bad[k] = 0; S_worst[k] = 0; S_extra[k] = 0
		S_grid[k] = 0; S_c2b[k] = 0; S_cnt[k] = 0; S_span[k] = 0; C_n[k] = 0; C_2[k] = 0; C_d[k] = 0; C_e[k] = 0; S_hab[k] = 0; O_ticks[k] = 0; O_naive[k] = 0; O_two[k] = 0; S_crowd[k] = 0; U_run[k] = 0; U_pg[k] = 0; U_pf[k] = 0; PW_on[k] = 0
	}
	if (sec - QUALIFY - 2 > F_first[f]) F_first[f] = sec - QUALIFY - 2
	FT_n[f] = 0; FTP_n[f] = 0; F_ft0[f] = sec
	F_sid[f] = sec "_" (++SIDN)
	F_pbn[f] = 0; F_pbv[f] = ""; F_pbc[f] = 0; pb_read()
	F_moved[f] = 0; snap_wipe(f); blame_wipe(f); size_wipe(f)
	stk = F_lip[f] ":" F_lport[f] ">" F_rport[f]
	if (!(stk in ST_f) || !(ST_f[stk] in F_seen) || !F_active[ST_f[stk]] || ST_f[stk] == f) { ST_f[stk] = f; ST_cur[stk] = F_rip[f]; ST_n[stk] = 0 }
	F_unn[f] = (NGP > 0 && kindof(F_rport[f], F_rip[f]) == "") ? 1 : 0
	print "START " F_sid[f] " " F_lip[f] " -> " F_rip[f] ":" F_rport[f]
	if (!REPLAY) system(SELF " _probe_start " F_sid[f] " " F_rip[f] " " F_lip[f] " " F_rport[f] " " (kindof(F_rport[f], F_rip[f]) == "" ? "unnamed" : "named") " >/dev/null 2>&1 &")
}

function load_sum(file,    line, p) {
	split("", PS)
	while ((getline line < file) > 0) {
		p = index(line, "=")
		if (p > 0) PS[substr(line, 1, p - 1)] = substr(line, p + 1)
	}
	close(file)
}

function probe_score(pfx, kind,    n, jit, loss, med, A, B, L, s) {
	PD_j = 0; PD_l = 0; PD_m = 0
	n = PS[pfx "_n"] + 0
	if (n < 10) return "-"
	jit = PS[pfx "_jit"] + 0; loss = PS[pfx "_loss"] + 0; med = PS[pfx "_med"] + 0
	if (kind == "server") { A = 1; B = 6; L = 12 }
	else if (kind == "serverudp") { A = 1; B = 6; L = 0 }   # servers ration replies to these probes, so unanswered ones say nothing about the route
	else if (kind == "lan") { A = 0.5; B = 10; L = 15 }
	else { A = 3; B = 3; L = 6 }          # router hops answer ping lazily: be lenient
	PD_j = clamp((jit - A) * B, 0, 35); PD_l = clamp(loss * L, 0, 45); PV_j = jit; PV_l = loss; PV_m = med
	s = 100 - PD_j - PD_l
	# No points for distance since 0.48.3 (the owner's call): a steady route to a server far away is a good
	# route that is long, and every United States match had read Route 80 for nothing that went wrong. The
	# ping is still said, under the score, as a fact with no points attached.
	return int(clamp(s, 0, 100) + 0.5)
}

# The end of a match is not part of it (0.47.4). A Call of Duty match in France was clean for fourteen and a
# half minutes; then the server dropped to a quarter of its rate for five seconds, the game went to another
# address on the same ports (the next lobby), sent twelve seconds from there and stopped. Stitching carried the
# session over, the slow seconds counted as eight freezes, and the server lost 20 points for the match ending.
# So the running totals are noted at the end of every window (the last nine are kept), and a session that
# ends within thirty seconds of moving address is scored as it stood ten seconds before the move.
# the running totals a snapshot keeps, by number
function sget(k, j) {
	if (j == 1) return S_ticks[k] + 0; if (j == 2) return S_late[k] + 0; if (j == 3) return S_naive[k] + 0; if (j == 4) return S_dly[k] + 0
	if (j == 5) return S_gaps[k] + 0; if (j == 6) return S_frz[k] + 0; if (j == 7) return S_stut[k] + 0; if (j == 8) return S_dev[k] + 0
	if (j == 9) return S_devn[k] + 0; if (j == 10) return S_win[k] + 0; if (j == 11) return S_bad[k] + 0; if (j == 12) return S_worst[k] + 0
	if (j == 13) return S_rn[k] + 0; if (j == 14) return S_extra[k] + 0; if (j == 15) return S_two[k] + 0; if (j == 16) return S_grid[k] + 0
	if (j == 17) return S_c2b[k] + 0; if (j == 18) return S_cnt[k] + 0; if (j == 19) return S_span[k] + 0
	if (j == 20) return C_n[k] + 0; if (j == 21) return C_2[k] + 0; if (j == 22) return C_d[k] + 0; if (j == 23) return C_e[k] + 0
	if (j == 24) return S_hab[k] + 0; if (j == 25) return O_ticks[k] + 0; if (j == 26) return O_naive[k] + 0; if (j == 27) return O_two[k] + 0
	return S_crowd[k] + 0
}
function sset(k, j, v) {
	if (j == 1) S_ticks[k] = v; else if (j == 2) S_late[k] = v; else if (j == 3) S_naive[k] = v; else if (j == 4) S_dly[k] = v
	else if (j == 5) S_gaps[k] = v; else if (j == 6) S_frz[k] = v; else if (j == 7) S_stut[k] = v; else if (j == 8) S_dev[k] = v
	else if (j == 9) S_devn[k] = v; else if (j == 10) S_win[k] = v; else if (j == 11) S_bad[k] = v; else if (j == 12) S_worst[k] = v
	else if (j == 13) S_rn[k] = v; else if (j == 14) S_extra[k] = v; else if (j == 15) S_two[k] = v; else if (j == 16) S_grid[k] = v
	else if (j == 17) S_c2b[k] = v; else if (j == 18) S_cnt[k] = v; else if (j == 19) S_span[k] = v
	else if (j == 20) C_n[k] = v; else if (j == 21) C_2[k] = v; else if (j == 22) C_d[k] = v; else if (j == 23) C_e[k] = v
	else if (j == 24) S_hab[k] = v; else if (j == 25) O_ticks[k] = v; else if (j == 26) O_naive[k] = v; else if (j == 27) O_two[k] = v
	else S_crowd[k] = v
}
function snap(f,    i, d, k, di, j) {
	i = (SN_n[f]++) % SNK; SN_t[f, i] = cursec
	for (di = 1; di <= 2; di++) { d = (di == 1) ? "D" : "U"; k = f SUBSEP d; for (j = 1; j <= SNV; j++) SN[f, i, d, j] = sget(k, j) }
}
function snap_load(f, b,    d, k, di, j) {
	for (di = 1; di <= 2; di++) { d = (di == 1) ? "D" : "U"; k = f SUBSEP d; for (j = 1; j <= SNV; j++) sset(k, j, SN[f, b, d, j]) }
	# a pause counted at the end of a window that has just been taken back is not waiting to be taken back again
	U_pg[f SUBSEP "U"] = 0; U_pf[f SUBSEP "U"] = 0; PW_on[f SUBSEP "D"] = 0
}
# The game pausing is nobody's fault (0.48.2). An audit of sixty of the owner's matches against their own
# per-second timelines found the same shape again and again where a match ends or a round changes: the
# server drops to a quarter of its rate for a second or two, then server and PC both fall silent for one
# to two seconds, then the quarter rate again. The PC stops sending because the game has stopped, which no
# fault on the line, the route or the server can make it do: a stalled server or a dead line leaves the PC
# sending. Scored as it came, that shape cost one clean match 22 points for "7 freezes", and gave the PC
# "pauses" in most matches. So a window in which both directions have a gap of half a second or more is a
# pause in the game: it, the window before it and the one after are not scored, for either side.
function pause_off(f,    n, b) {
	n = SN_n[f] + 0
	if (F_pskip[f] == 1) { F_pskip[f] = 0; if (n >= 1) snap_load(f, (n - 1) % SNK); return }
	if (!(GP[f, "D"] && GP[f, "U"])) return
	F_gpause[f]++; F_pskip[f] = 1
	if (n >= 2) snap_load(f, (n - 2) % SNK)
	else if (n == 1) snap_load(f, 0)
}
# And an ending with no move (0.48.6): a Rocket League match, clean throughout, had its one "freeze" (167 ms)
# three seconds before its stream stopped for good, and its PC's one "pause" in the same seconds. A server
# that dies leaves no gap to count, because no packet follows the silence; what does get counted in the
# last seconds of a stream that then stops is the server winding the match down. So when anything was
# counted against either side in the last ten seconds, the session is scored as it stood before them.
# A match whose last ten seconds were clean, or no worse than the rest of it, is left exactly as it was.
# And play that had already stopped (0.50.1). The first Rocket League matches on 0.50.0 felt fine and scored
# 97, 91 and 94, every point lost in their closing seconds: a server freeze 39 seconds before the stream
# stopped in one, the PC "pausing" for 624 ms 27 seconds before. A capture of the third showed what happens
# there. At the final whistle the PC's packets shrink by a fifth (from 85 bytes to 68: no more inputs to
# send) and the server's by half, in the same second as a wait of 146 ms from the server and 124 from the
# PC; eight seconds on the scene changes again with another wait; sixteen seconds after the whistle the
# stream stops. A fault on the line does not change the size of what the PC sends: a player still playing
# still sends inputs, and the server still has a world to describe. So the mean size of each side's packets
# is kept a window at a time (size_note), and when the windows running up to the end of the stream all have
# the PC's under 0.85 of the match's usual size or the server's under 0.70, for 5 to 90 seconds, play had
# stopped where they began, and the match is scored as it stood a window before that. (0.85, because a quiet
# spell of play was seen to dip to 0.86. The server's side is there because on another Rocket League
# server the PC's packets after the whistle were 0.92 of usual, not 0.80, while the server's were half.)
# Only a stretch that runs to the end counts: a replay or a death in the middle shrinks the packets too,
# and what goes wrong in the middle of a match is still the match.
function size_note(f,    ku, kd, i, su, sd) {
	ku = f SUBSEP "U"; kd = f SUBSEP "D"
	su = (WC[ku] >= 10) ? WB[ku] / WC[ku] : -1
	sd = (WC[kd] >= 10) ? WB[kd] / WC[kd] : -1
	WB[ku] = 0; WC[ku] = 0; WB[kd] = 0; WC[kd] = 0
	if (!F_active[f]) return
	i = (ZN[f]++) % SNK; ZU[f, i] = su; ZD[f, i] = sd; ZT[f, i] = cursec
	if (su > 0 && sd > 0 && ZLn[f] < 4000) { ZLn[f]++; ZL[f, ZLn[f]] = su; ZM[f, ZLn[f]] = sd }
}
function size_usual(f, w,    n, i, j, v, A) {
	n = ZLn[f] + 0
	for (i = 1; i <= n; i++) A[i] = w ? ZM[f, i] : ZL[f, i]
	for (i = 2; i <= n; i++) { v = A[i]; for (j = i - 1; j >= 1 && A[j] > v; j--) A[j + 1] = A[j]; A[j + 1] = v }
	return A[int((n + 1) / 2)]
}
function play_stopped(f,    j, u, d, tu, td, q, t1) {
	if (ZLn[f] + 0 < 12) return 0
	tu = size_usual(f, 0); td = size_usual(f, 1)
	q = 0; t1 = 0
	for (j = ZN[f] - 1; j >= 0 && j > ZN[f] - 1 - SNK; j--) {
		u = ZU[f, j % SNK]; d = ZD[f, j % SNK]
		if (u < 0 || d < 0) continue             # too little sent to say: the stream stopping, or a thin window
		if (u > 0.85 * tu && d > 0.70 * td) break
		q++; t1 = ZT[f, j % SNK]
	}
	return (q >= 1 && q <= 18) ? t1 - 10 : 0
}
function size_wipe(f,    i) {
	for (i = 0; i < SNK; i++) { delete ZU[f, i]; delete ZD[f, i]; delete ZT[f, i] }
	for (i = 1; i <= ZLn[f] + 0; i++) { delete ZL[f, i]; delete ZM[f, i] }
	delete ZN[f]; delete ZLn[f]
}
function tail_off(f,    i, b, bt, d, k, di, cut, kd, ku, mv, bf, tf, tt, qc) {
	F_tailcut[f] = 0
	mv = (F_movet[f] > 0 && F_last[f] - F_movet[f] <= 30)
	cut = mv ? F_movet[f] - 10 : F_last[f] - 10; b = -1; bt = 0
	qc = play_stopped(f)
	if (qc > 0 && qc < cut) cut = qc; else qc = 0
	for (i = 0; i < SNK; i++) if (((f, i) in SN_t) && SN_t[f, i] <= cut && SN_t[f, i] > bt) { b = i; bt = SN_t[f, i] }
	if (b < 0 || SN[f, b, "D", 10] < 6) return
	kd = f SUBSEP "D"; ku = f SUBSEP "U"
	if (qc) {
		# nothing counted after play stopped: nothing to take back, and the record keeps its full length
		if (S_frz[kd] + S_stut[kd] + S_naive[kd] + S_late[kd] + S_dly[kd] + S_gaps[ku] <= SN[f, b, "D", 6] + SN[f, b, "D", 7] + SN[f, b, "D", 3] + SN[f, b, "D", 2] + SN[f, b, "D", 4] + SN[f, b, "U", 5]) return
	} else if (!mv) {
		# only where the faults crowd into the ending: five times as thick there as in the match before it.
		# A match that was rough all through keeps its last seconds, which were no different from the rest
		# (one-slot gaps are left out of the count: on a server with empty slots of its own they are everywhere)
		bf = SN[f, b, "D", 6] + SN[f, b, "D", 7] + SN[f, b, "D", 3] - SN[f, b, "D", 15] + SN[f, b, "U", 6]
		tf = S_frz[kd] + S_stut[kd] + S_naive[kd] - S_two[kd] + S_frz[ku] - bf
		tt = S_ticks[kd] - SN[f, b, "D", 1]; if (tt < 1) tt = 1
		if (tf <= 0 || tf * SN[f, b, "D", 1] <= 5 * bf * tt) return
	}
	snap_load(f, b)
	F_tailcut[f] = int(F_last[f] - bt)
	print "TAIL " F_sid[f] " the last " F_tailcut[f] " s not scored: " (qc ? "play had stopped" : (mv ? "the match ended and the game moved on" : "the match was ending"))
}
function snap_wipe(f,    i, d, di, j) {
	for (i = 0; i < SNK; i++) { delete SN_t[f, i]; for (di = 1; di <= 2; di++) { d = (di == 1) ? "D" : "U"; for (j = 1; j <= SNV; j++) delete SN[f, i, d, j] } }
	delete SN_n[f]; delete F_movet[f]; delete F_tailcut[f]; delete F_gpause[f]; delete F_pskip[f]; delete GP[f, "D"]; delete GP[f, "U"]
}

function session_end(f, sec,    kd, ku, dur, dsec, usec, tick, dnom, djit, djrel, dlate, dlost, dclump, dfrz, dstut, dbad, p10,
		uhz, unom, ujit, ujrel, ustall, uhitch, upp, s_srv, s_route, s_line, s_pc, s_lan, overall, rating, reliable,
		wsum, w, i, kk, mk, msum, dj, df, trl, grid, hab, mis, dF, djf, bn, bf, code, vtext, farkind, route_ign, s_route_shown, line_ign, s_line_shown, conf, cwhy, s_pc_shown, pc_low, loc, rep, out, ip, when, note, avg, sumfile, wan_avg,
		y_srv, y_route, y_line, y_pc) {
	kd = f SUBSEP "D"; ku = f SUBSEP "U"
	ip = F_rip[f]
	dur = F_last[f] - F_first[f]
	tail_off(f)
	dsec = (S_win[kd] + 0) * WIN; usec = (S_win[ku] + 0) * WIN

	split("", PS)
	if (!REPLAY) {
		system(SELF " _probe_stop " F_sid[f])
		sumfile = RUN "/probe." F_sid[f] "/sum"
		load_sum(sumfile)
		QM = ""; if ((getline QM < (RUN "/probe." F_sid[f] "/qm.json")) <= 0) QM = ""
		HOPJ = ""; if ((getline HOPJ < (RUN "/probe." F_sid[f] "/hops.json")) <= 0) HOPJ = ""
		close(RUN "/probe." F_sid[f] "/hops.json")
		if (HOPJ !~ /^\[.*\]$/) HOPJ = ""
		close(RUN "/probe." F_sid[f] "/qm.json")
		PBJ = ""; if ((getline PBJ < (RUN "/probe." F_sid[f] "/pb.json")) <= 0) PBJ = ""
		close(RUN "/probe." F_sid[f] "/pb.json")
		if (PBJ !~ /^\{.*\}$/) PBJ = ""
		NETJ = ""; if ((getline NETJ < (RUN "/probe." F_sid[f] "/net.json")) <= 0) NETJ = ""
		close(RUN "/probe." F_sid[f] "/net.json")
		if (NETJ !~ /^\{.*\}$/) NETJ = ""
		TRN = 0
		while ((getline trl < (RUN "/probe." F_sid[f] "/trace")) > 0) if (trl ~ /^ *[0-9]+ /) TR[++TRN] = clean(trl)
		close(RUN "/probe." F_sid[f] "/trace")
	} else { TRN = 0; QM = ""; HOPJ = ""; PBJ = ""; if (PROBESUM != "") load_sum(PROBESUM) }

	if (dsec < 20 || S_ticks[kd] + 0 == 0) {
		print "END " F_sid[f] " " ip " too short to judge (" int(dur) "s)"
		if (!REPLAY) system("rm -rf " RUN "/probe." F_sid[f])
		if (NGP > 0 && kindof(F_rport[f], ip) == "") strike(ip, F_rport[f])
		return
	}

	# --- server rhythm (downstream)
	# the slot is the server's own interval; the rate is what arrived, which on a server that leaves slots
	# empty is fewer than its clock ticks (Rocket League: a 15.4 ms slot, 59 updates a second)
	dnom = median_rate(kd, 1); tick = median_rate(kd)
	grid = isgrid(kd); hab = habit(kd)
	mis = grid ? missing(kd) : 0
	dF = (dnom > 30) ? dnom : 30
	djit = (S_devn[kd] > 0) ? S_dev[kd] / S_devn[kd] : 0
	if (!grid) djit = 0                  # no beat to be uneven against
	djrel = 100 * djit / dnom; djf = 100 * djit / dF
	dlate = 100 * S_late[kd] / (S_ticks[kd] + mis)
	dclump = 100 * S_dly[kd] / (S_ticks[kd] + mis)
	dlost = 100 * mis / (S_ticks[kd] + mis)

	# A port nobody has named has to look like a game before it is kept: two minutes of play, and a
	# steady stream of updates. Calls and launchers use unknown ports too; they come in short bursts,
	# or at a rate that keeps changing, which shows here as missing updates. A game on the built-in
	# list, or one the owner has named or added, is always kept. (NGP is 0 only in tests run without
	# the label files.)
	# (Where the stream keeps no beat there is nothing missing to count: it is kept unless it was rough for a
	# third of its length, so that another player's machine hosting a match can still be given a name.)
	if (NGP > 0 && kindof(F_rport[f], ip) == "" && (dsec < 120 || (grid ? dlost >= 15 : 100 * roughwin(kd) >= 30 * S_win[kd]))) {
		kk = (dsec < 120) ? "short" : "unsteady"
		print "END " F_sid[f] " " ip " not kept: unnamed port " F_rport[f] ", " kk
		skip_note(ip, F_rport[f], sec); SK_n[ip ":" F_rport[f]] += 300; SK_why[ip ":" F_rport[f]] = kk
		if (!REPLAY) system("rm -rf " RUN "/probe." F_sid[f])
		# said once for a server and port; the second time it is left alone, which has a line of its own
		if (strike(ip, F_rport[f]) == 1 && !REPLAY) {
			system("logger -t matchwatch 'Not recorded: a stream on unnamed port " (F_rport[f] + 0) " (" (kk == "short" ? "under two minutes" : "no steady update rate") "). If it was a game, add it under Tools, Games.'")
		}
		return
	}
	dfrz = S_frz[kd] + 0; dstut = S_stut[kd] + 0
	dbad = 100 * roughwin(kd) / S_win[kd]
	p10 = 600 / dsec
	# Jitter and lateness are judged against what a game can hide, one update or 30 ms (0.50.0): as shares of
	# the server's own interval they cost a fast server points for unevenness nobody can feel.
	s_srv = 100 - clamp((djf - 10) * 1.5, 0, 30) - clamp((dlate + dclump) * 4, 0, 25) - clamp((dlost - 0.1) * 12, 0, 35) - clamp((dlost - 3) * 3, 0, 15) - clamp(dstut * p10 / 10 * 2, 0, 30) - clamp(dfrz * p10 * 5, 0, 20) - clamp((dbad - 5) * 0.4, 0, 20)
	s_srv = int(clamp(s_srv, 0, 100) + 0.5)
	WN = 0
	why_add(clamp((djf - 10) * 1.5, 0, 30), sprintf("Uneven timing: jitter of %.1f ms", djit))
	why_add(clamp((dlate + dclump) * 4, 0, 25), sprintf("%.1f%% of updates came late or in clumps", dlate + dclump))
	# "seem to": the router sees gaps, not what the server sent (0.49.0). Three wrong scores in one week were
	# this figure stated as fact when it was a reading of the gaps.
	why_add(clamp((dlost - 0.1) * 12, 0, 35) + clamp((dlost - 3) * 3, 0, 15), sprintf("%.2f%% of updates seem to be missing", dlost))
	why_add(clamp(dstut * p10 / 10 * 2, 0, 30), plural(dstut, "stutter") " over 50 ms")
	why_add(clamp(dfrz * p10 * 5, 0, 20), plural(dfrz, "freeze") " over 100 ms")
	why_add(clamp((dbad - 5) * 0.4, 0, 20), sprintf("Rough for %.0f%% of the match", dbad))
	y_srv = why_out(s_srv, "")

	# --- your PC (upstream cadence + LAN)
	if (usec >= 10 && S_ticks[ku] > 0) {
		uhz = median_rate(ku); unom = 1000 / uhz
		ujit = (S_devn[ku] > 0) ? S_dev[ku] / S_devn[ku] : 0
		ujrel = 100 * ujit / unom
		ustall = S_gaps[ku] + 0; uhitch = S_frz[ku] + 0
		# rate per ten minutes; short sessions are not scaled up, a couple of pauses while joining is normal
		upp = 600 / (usec < 300 ? 300 : usec)
		s_pc = 100 - clamp((ujrel - 60) * 0.3, 0, 10) - clamp(uhitch * upp * 2, 0, 45)
		s_lan = probe_score("lan", "lan")
		if (s_lan != "-") s_pc -= (100 - s_lan)
		s_pc = int(clamp(s_pc, 0, 100) + 0.5)
		why_add(clamp((ujrel - 60) * 0.3, 0, 10), sprintf("Uneven sending: jitter was %.0f%% of one update", ujrel))
		why_add(clamp(uhitch * upp * 2, 0, 45), plural(uhitch, "pause") " over 100 ms in what it sent")
		why_add(PD_j, sprintf("Router to PC jitter %.1f ms", PV_j)); why_add(PD_l, sprintf("%.1f%% loss between router and PC", PV_l))
	} else { uhz = "-"; ujit = "-"; ustall = "-"; uhitch = "-"; s_pc = "-" }
	y_pc = why_out(s_pc, "Too little was sent to judge")

	s_pc_shown = s_pc
	if (PCSCORE == 0) s_pc = "-"       # shown in the report, left out of the overall score and verdict

	# --- route and line (active probes, if they answered)
	farkind = (PS["far_kind"] != "") ? PS["far_kind"] : "-"
	s_route = probe_score("far", farkind)
	why_add(PD_j, sprintf("Ping jitter %.1f ms", PV_j)); why_add(PD_l, sprintf("%.1f%% of pings lost", PV_l))
	y_route = why_out(s_route, "Nothing on the way answered probes")
	if (s_route != "-" && PV_m >= 60) y_route = ((y_route == "Nothing to fault") ? "Nothing to fault" : y_route) sprintf(". Ping %.0f ms: far away, so what you see is that much older, but that is distance and costs no points", PV_m)
	s_line = probe_score("near", "hop")
	why_add(PD_j, sprintf("Jitter %.1f ms to your provider", PV_j)); why_add(PD_l, sprintf("%.1f%% loss to your provider", PV_l))
	y_line = why_out(s_line, "Your provider's first hop did not answer")

	# --- game traffic is the ground truth: when it arrived cleanly, a rougher-looking
	# probe (servers rate-limit and deprioritise probe replies) must not drag scores down
	route_ign = 0; s_route_shown = s_route
	if (s_route != "-" && s_srv >= 80 && s_route < s_srv) { route_ign = 1; s_route = "-" }
	# The same for the line (0.48.2): every update of the match crossed it, so when they arrived cleanly a
	# rougher ping to the provider's first hop is the pings, not the line. Seen: a firewall package on the
	# owner's router limiting ping replies to 25 a second, read as 1 to 2% "loss to your provider" in
	# fourteen matches that had lost nothing.
	line_ign = 0; s_line_shown = s_line
	if (s_line != "-" && s_srv >= 80 && s_line < s_srv) { line_ign = 1; s_line = "-" }
	# And by when (0.50.0): pings that were no worse in the seconds the stream stalled than in the rest of the
	# match are a habit of whatever answers them, not the cause, and do not count; pings that went wrong with
	# the stream are the cause, however good their sums look.
	bn = blame(f, "near"); bf = blame(f, "far")
	if (bn == 1 && farkind != "server" && farkind != "serverudp" && PS["far_ip"] == PS["near_ip"]) bf = -1
	if (s_srv < 80) {
		if (s_route != "-" && s_route < 70 && bf == 0) { route_ign = 2; s_route = "-" }
		if (s_line != "-" && s_line < 70 && bn == 0) { line_ign = 2; s_line = "-" }
		if (bn == 1 && s_line_shown != "-") { if (s_line_shown > 65) s_line_shown = 65; s_line = s_line_shown; line_ign = 0; y_line = "Its pings went wrong in the same seconds the game's updates did" }
		else if (bf == 1 && s_route_shown != "-") { if (s_route_shown > 65) s_route_shown = 65; s_route = s_route_shown; route_ign = 0; y_route = "Its pings went wrong in the same seconds the game's updates did" }
	} else { bn = -1; bf = -1 }

	# --- overall
	wsum = 0; overall = 0
	overall += s_srv * 0.45; wsum += 0.45
	if (s_route != "-") { overall += s_route * 0.25; wsum += 0.25 }
	if (s_line != "-") { overall += s_line * 0.15; wsum += 0.15 }
	if (s_pc != "-") { overall += s_pc * 0.15; wsum += 0.15 }
	overall = overall / wsum
	# a match is only as good as its weakest part
	w = s_srv
	if (s_route != "-" && s_route < w) w = s_route
	if (s_line != "-" && s_line < w) w = s_line
	if (s_pc != "-" && s_pc < w) w = s_pc
	overall = int(0.6 * w + 0.4 * overall + 0.5)
	if (s_route != "-") {
		rating = s_srv * 0.65 + s_route * 0.35
		rating = int(0.7 * (s_srv < s_route ? s_srv : s_route) + 0.3 * rating + 0.5)
	} else rating = s_srv
	s_route = s_route_shown; s_pc = s_pc_shown
	pc_low = (PCSCORE != 0 && s_pc != "-" && s_pc < 65)
	reliable = ((s_line == "-" || s_line >= 70) && dsec >= 60 && !(bn == 1 && s_srv < 80)) ? 1 : 0

	# --- verdict
	if (dsec < 60) {
		code = "short"
		vtext = "Under a minute of play was analysed, which is too little to judge fairly. The figures are for information only."
	} else if (bn == 1 && s_srv < 70) {
		code = "line"
		vtext = sprintf("Your own line. In %d of the %d seconds the game's updates stalled, pings to your provider's first hop were slow or lost as well. The server can't be judged fairly from this match.", BIB[f, "near"], BI[f, "near"])
	} else if (s_line != "-" && s_line < 70) {
		code = "line"
		vtext = "Your own line was unstable (first ISP hop). The server can't be judged fairly from this match."
	} else if (pc_low && s_srv >= 70) {
		code = "pc"
		vtext = "Your PC sent its updates unevenly (stalls or hitches). Check for frame drops; the server looked fine."
	} else if (s_srv < 70 && bf == 1) {
		code = "route"
		vtext = sprintf("The route to this server. In %d of the %d seconds its updates stalled, pings %s were slow or lost as well%s.", BIB[f, "far"], BI[f, "far"], (farkind ~ /^server/) ? "to it" : "towards it", (bn == 0) ? ", while your own line stayed steady" : "")
	} else if (s_srv < 70 && bf == 0 && farkind ~ /^server/) {
		code = "server"
		vtext = "The server itself. When its updates stalled, pings to it" ((bn == 0) ? " and to your provider" : "") " stayed as steady as in the rest of the match."
	} else if (s_srv < 70 && bf == 0) {
		code = "server"
		vtext = "Updates arrived unevenly while pings along the route stayed as steady as in the rest of the match: most likely the server."
	} else if (s_srv < 70) {
		if (s_route != "-" && farkind ~ /^server/) {
			if (s_route < 70) { code = "route"; vtext = "The route to this server was unstable (ping to it showed jitter or loss)." }
			else { code = "server"; vtext = "The server itself sent updates unevenly while the route to it was clean." }
		} else if (s_route != "-" && s_route < 60) {
			code = "route"; vtext = "The route towards this server was unstable (last hop that answers ping showed jitter or loss)."
		} else if (s_route != "-") {
			code = "server"; vtext = "Updates arrived unevenly while the route looked clean as far as it can be probed: most likely the server."
		} else {
			code = "server_or_route"; vtext = "Updates arrived unevenly. Nothing along the path answers ping, so server and route can't be told apart."
		}
	} else if (route_ign && s_route < 70) {
		code = "ok_ping_rough"; vtext = "Clean match. Game traffic arrived steadily; probes to the server looked rougher, which usually means it limits probe replies, so that is ignored."
	} else {
		code = "clean"; vtext = "Clean match. Nothing on your side, the route or the server stood out."
	}
	if (code != "pc" && code != "short" && pc_low) vtext = vtext " Your PC also sent unevenly."

	s_line = s_line_shown
	# How far to trust this (0.49.0): said with the verdict, because a figure read from two minutes of an
	# unfamiliar stream is not the same thing as one read from fifteen of a steady one. Low: under two minutes,
	# a port nobody has named, or a match measured after the ping buffer. Medium: under five minutes, a server
	# with a rhythm or extras of its own that had to be allowed for, or nothing on the way answering probes.
	conf = "high"; cwhy = ""
	if (dsec < 300) { conf = "medium"; cwhy = "under five minutes were analysed" }
	# extras hide what goes missing only while they last: a few in a long match (Call of Duty has some in
	# every one) take nothing from the whole; from three in a hundred updates they do (0.51.1)
	if (hab >= 0.01 || S_extra[kd] > 0.03 * tick * dsec) { conf = "medium"; cwhy = cwhy (cwhy == "" ? "" : "; ") "this server's stream has habits of its own that were allowed for" }
	if (!grid) { conf = "medium"; cwhy = cwhy (cwhy == "" ? "" : "; ") "this server keeps no steady beat, so missing updates could not be counted" }
	# a game's habits are learnt on its first matches: until three are on file, say so
	kk = gamename(F_rport[f], ip); if (kk == "") kk = "port " (F_rport[f] + 0)
	if (NGP > 0 && GN[kk] + 0 < 3) { if (conf == "high") conf = "medium"; cwhy = cwhy (cwhy == "" ? "" : "; ") "one of the first matches of this game recorded here" }
	if (reliable) GN[kk]++
	if (s_route_shown == "-" && s_line == "-") { conf = "medium"; cwhy = cwhy (cwhy == "" ? "" : "; ") "nothing on the way answered probes, so the blame cannot be split" }
	if (dsec < 120) { conf = "low"; cwhy = "under two minutes were analysed" }
	if (NGP > 0 && kindof(F_rport[f], ip) == "") { conf = "low"; cwhy = cwhy (cwhy == "" ? "" : "; ") "the port has no name, so this may not be a game" }
	if (PBJ != "") { conf = "low"; cwhy = cwhy (cwhy == "" ? "" : "; ") "measured after the ping buffer" }
	loc = ""
	if (PS["city"] != "") loc = PS["city"]
	if (PS["cc"] != "") loc = (loc != "" ? loc ", " : "") PS["cc"]
	wan_avg = (F_wn[f] > 0) ? F_wsum[f] / F_wn[f] : "-"

	# --- reputation
	if (reliable) { REP_n[ip]++; REP_sum[ip] += rating; R24_n[pfx(ip)]++; R24_sum[pfx(ip)] += rating }

	# --- report
	when = strftime("%Y-%m-%d %H:%M", int(F_first[f]))
	rep = "==================== matchwatch ====================\n"
	rep = rep "Match    " when "  (" fmtdur(dur) ", " fmtdur(dsec) " analysed)\n"
	rep = rep "Server   " ip ":" F_rport[f] (loc != "" ? "  " loc : "") (PS["org"] != "" ? "  -  " PS["org"] : "") (PS["asn"] != "" ? " (" PS["asn"] ")" : "") "\n"
	rep = rep "Device   " F_lip[f] "\n\n"
	rep = rep "OVERALL  " overall "/100  " grade(overall) "        Server rating " rating "/100" (reliable ? "" : "  (not counted: " (dsec < 60 ? "match too short" : "your line was unstable") ")") "\n"
	rep = rep "Verdict  " vtext "\n\n"
	rep = rep "SERVER RHYTHM   " s_srv "/100  " grade(s_srv) "\n"
	rep = rep sprintf("  Update rate          %.1f per second\n", tick)
	if (grid) rep = rep sprintf("  Timing jitter        %.2f ms  (%.1f%% of one update)\n", djit, djrel)
	else rep = rep "  Timing jitter        n/a  (it keeps no steady beat to be uneven against)\n"
	rep = rep sprintf("  Late updates         %.2f%%\n", dlate)
	rep = rep sprintf("  Arrived in clumps    %.2f%%  (held up on the way, then delivered together)\n", dclump)
	if (grid) rep = rep sprintf("  Missing updates      %.2f%%  (estimated from gaps: lost on the way or never sent)\n", dlost)
	else rep = rep "  Missing updates      n/a  (it keeps no steady beat to count them against)\n"
	rep = rep sprintf("  Stutters over 50 ms  %d   (%d of them over 100 ms; waits that much past its usual. Longest interval %.0f ms)\n", dstut, dfrz, S_worst[kd] + 0)
	rep = rep sprintf("  Rough stretches      %.0f%% of the match\n", dbad)
	if (hab >= 0.01) rep = rep sprintf("  Its own rhythm       leaves %.0f%% of its slots empty, never two together: not counted as missing\n", 100 * hab)
	rep = rep "ROUTE           " (s_route == "-" ? "n/a  (neither the server nor the hops before it answer probes)" : s_route "/100  " grade(s_route) (route_ign == 1 ? "  (not counted: game traffic itself arrived cleanly)" : (route_ign == 2 ? "  (not counted: its pings were no worse when the game's updates stalled)" : ""))) "\n"
	if (s_route != "-") {
		rep = rep "  Probed               " (farkind == "server" ? "the server itself" : (farkind == "serverudp" ? "the server itself (by UDP probe; it ignores ping)" : "last hop that answers, " PS["far_ip"])) "\n"
		if (farkind == "serverudp") rep = rep sprintf("  Ping                 %.1f ms typical, %.1f ms worst 5%%, jitter %.2f ms\n  Probes answered      %.0f%%  (servers ration these replies; this is not packet loss in your game)\n", PS["far_med"], PS["far_p95"], PS["far_jit"], 100 - PS["far_loss"])
		else rep = rep sprintf("  Ping                 %.1f ms typical, %.1f ms worst 5%%, jitter %.2f ms, loss %.1f%%\n", PS["far_med"], PS["far_p95"], PS["far_jit"], PS["far_loss"])
	}
	if (PS["hops"] != "") rep = rep "  Hops                 " PS["hops"] "\n"
	rep = rep "YOUR LINE       " (s_line == "-" ? "n/a  (first ISP hop does not answer ping)" : s_line "/100  " grade(s_line) (line_ign == 1 ? "  (not counted: game traffic itself arrived cleanly)" : (line_ign == 2 ? "  (not counted: its pings were no worse when the game's updates stalled)" : ""))) "\n"
	if (s_line != "-") rep = rep sprintf("  First ISP hop        %s: %.1f ms typical, jitter %.2f ms, loss %.1f%%\n", PS["near_ip"], PS["near_med"], PS["near_jit"], PS["near_loss"])
	if (wan_avg != "-") rep = rep sprintf("  Other traffic        average %.1f Mbit/s down, peak %.1f down / %.1f up\n", wan_avg, F_wpk[f], F_wupk[f])
	rep = rep "YOUR PC         " (s_pc == "-" ? "n/a" : s_pc "/100  " grade(s_pc) (PCSCORE == 0 ? "  (not counted: PC_SCORE=0)" : "")) "\n"
	if (s_pc != "-") {
		rep = rep sprintf("  Send rate            %.1f per second\n", uhz)
		rep = rep sprintf("  Send jitter          %.2f ms  (follows your frame rate; not scored unless extreme)\n", ujit)
		rep = rep sprintf("  Pauses over 100 ms   %d   (worst %.0f ms; %d shorter ones over 50 ms are not scored)\n", uhitch, S_worst[ku] + 0, ustall - uhitch)
		if (PS["lan_n"] + 0 >= 10) rep = rep sprintf("  Router to PC         %.2f ms typical, jitter %.2f ms, loss %.1f%%\n", PS["lan_med"], PS["lan_jit"], PS["lan_loss"])
		else rep = rep "  Router to PC         n/a (PC does not answer ping; allow ICMP echo in its firewall to enable)\n"
	}
	msum = "-"
	if (M_n[f] > 0) {
		rep = rep "YOUR MARKS      " M_n[f] " moment" (M_n[f] == 1 ? "" : "s") " you flagged\n"
		msum = ""
		for (i = 1; i <= M_n[f]; i++) rep = rep sprintf("  %s into the match  %s\n", fmtdur(M_t[f, i] - F_first[f]), M_txt[f, i])
		for (kk in M_c) { split(kk, mk, SUBSEP); if (mk[1] == f && M_c[kk] > 0) msum = msum (msum != "" ? ", " : "") M_c[kk] " " (mk[2] == "none" ? "nothing on the network" : mk[2]) }
	}
	if (PS["qos_state"] == "top") rep = rep "QOSMATE         game traffic is going through the top priority queue\n"
	else if (PS["qos_state"] == "low") rep = rep "QOSMATE         game traffic is NOT reaching the top priority queue. Run during a match: matchwatch qos\n"
	else if (PS["qos_state"] == "unknown") rep = rep "QOSMATE         could not read how game traffic is marked. Run: matchwatch qos\n"
	if ((ip in REP_n) && REP_n[ip] > 0) rep = rep sprintf("\nThis server so far: average rating %d/100 over %d counted match(es)\n", REP_sum[ip] / REP_n[ip], REP_n[ip])
	rep = rep "====================================================\n"
	# --- history line (tab separated, 48 columns)
	out = int(F_first[f]) "\t" int(dur) "\t" dsec "\t" F_lip[f] "\t" ip "\t" F_rport[f] "\t" num(clean(PS["cc"])) "\t" num(clean(PS["city"])) "\t" num(clean(PS["org"])) "\t" num(clean(PS["asn"]))
	out = out "\t" r1(tick) "\t" (grid ? r2(djit) : "-") "\t" r2(dlate) "\t" (grid ? r2(dlost) : "-") "\t" r2(dclump) "\t" dfrz "\t" r1(dbad)
	out = out "\t" (uhz == "-" ? "-" : r1(uhz)) "\t" (ujit == "-" ? "-" : r2(ujit)) "\t" uhitch
	out = out "\t" farkind "\t" num(PS["far_med"]) "\t" num(PS["far_jit"]) "\t" num(PS["far_loss"])
	out = out "\t" num(PS["near_med"]) "\t" num(PS["near_jit"]) "\t" num(PS["near_loss"])
	out = out "\t" num(PS["lan_med"]) "\t" num(PS["lan_jit"]) "\t" num(PS["lan_loss"])
	out = out "\t" s_srv "\t" s_route "\t" s_line "\t" s_pc "\t" overall "\t" rating "\t" reliable "\t" code "\t" vtext
	out = out "\t" num(PS["lat"]) "\t" num(PS["lon"]) "\t" num(clean(PS["country"])) "\t" (wan_avg == "-" ? "-" : r1(wan_avg)) "\t" r1(F_wpk[f] + 0) "\t" num(PS["hops"])
	out = out "\t" (M_n[f] + 0) "\t" msum "\t" num(PS["qos_class"])
	if (!REPLAY) { print out >> HIST; close(HIST) }
	# the first proper match on a port nobody has named: say so once, because until it has a name
	# staying on places, the lobby alert and automatic blocking all leave it alone
	if (reliable && kindof(F_rport[f], ip) == "" && !(F_rport[f] in KPORT)) {
		print "NEWGAME " F_rport[f]
		if (!REPLAY) system(SELF " _newgame " (F_rport[f] + 0) " &")
	}
	KPORT[F_rport[f]] = 1; K24[pfx(ip)] = 1

	# --- full detail for the dashboard's match page
	if (!REPLAY || DETAILDIR != "") {
		dj = "{\"id\":" int(F_first[f]) ",\"start\":" int(F_first[f]) ",\"dur\":" int(dur) ",\"analysed\":" dsec
		dj = dj ",\"device\":" js(F_lip[f]) ",\"ip\":" js(ip) ",\"port\":" (F_rport[f] + 0) ",\"lport\":" (F_lport[f] + 0) ",\"label\":" js(gamename(F_rport[f], ip))
		dj = dj ",\"cc\":" js(PS["cc"]) ",\"city\":" js(PS["city"]) ",\"country\":" js(PS["country"]) ",\"org\":" js(PS["org"]) ",\"asn\":" js(PS["asn"])
		dj = dj ",\"tick\":" jn2(tick) ",\"nom\":" jn2(dnom) ",\"jit\":" (grid ? jn2(djit) : "null") ",\"jitpct\":" (grid ? jn2(djrel) : "null") ",\"late\":" jn2(dlate) ",\"clump\":" jn2(dclump) ",\"lost\":" (grid ? jn2(dlost) : "null") (grid ? "" : ",\"grid\":0")
		dj = dj ",\"stut\":" dstut ",\"freeze\":" dfrz ",\"worst\":" int(S_worst[kd] + 0) ",\"rough\":" jn2(dbad)
		dj = dj ",\"uprate\":" jn2(uhz) ",\"upnom\":" (uhz == "-" ? "null" : jn2(unom)) ",\"upjit\":" jn2(ujit) ",\"pauses\":" jn2(uhitch) ",\"stalls\":" jn2(ustall) ",\"upworst\":" int(S_worst[ku] + 0)
		dj = dj ",\"farkind\":" js(farkind) ",\"farip\":" js(PS["far_ip"]) ",\"ping\":" jn2(PS["far_med"]) ",\"pingp95\":" jn2(PS["far_p95"]) ",\"pingjit\":" jn2(PS["far_jit"]) ",\"pingloss\":" jn2(PS["far_loss"])
		dj = dj ",\"nearip\":" js(PS["near_ip"]) ",\"nearping\":" jn2(PS["near_med"]) ",\"nearjit\":" jn2(PS["near_jit"]) ",\"nearloss\":" jn2(PS["near_loss"])
		dj = dj ",\"lanping\":" jn2(PS["lan_med"]) ",\"lanjit\":" jn2(PS["lan_jit"]) ",\"lanloss\":" jn2(PS["lan_loss"])
		dj = dj ",\"wanavg\":" jn2(wan_avg) ",\"wanpeak\":" jn2(F_wpk[f] + 0) ",\"wanuppeak\":" jn2(F_wupk[f] + 0) ",\"hops\":" js(PS["hops"])
		dj = dj ",\"s_server\":" jn2(s_srv) ",\"s_route\":" jn2(s_route) ",\"s_line\":" jn2(s_line) ",\"s_pc\":" jn2(s_pc) ",\"overall\":" overall ",\"rating\":" rating
		dj = dj ",\"counted\":" reliable ",\"route_ign\":" (route_ign + 0) ",\"line_ign\":" (line_ign + 0) ",\"pc_counted\":" (PCSCORE != 0 ? 1 : 0) ",\"code\":" js(code) ",\"conf\":" js(conf) ",\"confwhy\":" js(cwhy) ",\"verdict\":" js(vtext) ",\"qos\":" js(PS["qos_state"])
		dj = dj ",\"why\":{\"server\":" js(y_srv) ",\"route\":" js(y_route) ",\"line\":" js(y_line) ",\"pc\":" js(y_pc) "}"
		PBL = -1; for (i = 0; i <= 40; i++) if ((S_pb[kd, i] + 0) > 0) PBL = i
		if (S_extra[kd] + 0 > 0) dj = dj ",\"extra\":" (S_extra[kd] + 0)
		if (BI[f, "far"] + BI[f, "near"] + BI[f, "lan"] > 0) dj = dj ",\"blame\":{\"far\":[" (BI[f, "far"] + 0) "," (BIB[f, "far"] + 0) "," (BO[f, "far"] + 0) "," (BOB[f, "far"] + 0) "],\"near\":[" (BI[f, "near"] + 0) "," (BIB[f, "near"] + 0) "," (BO[f, "near"] + 0) "," (BOB[f, "near"] + 0) "],\"lan\":[" (BI[f, "lan"] + 0) "," (BIB[f, "lan"] + 0) "," (BO[f, "lan"] + 0) "," (BOB[f, "lan"] + 0) "]}"
		if (PBL >= 0) { dj = dj ",\"pb\":{\"h\":["; for (i = 0; i <= PBL; i++) dj = dj (i ? "," : "") (S_pb[kd, i] + 0); dj = dj "]}" }
		if (PBJ != "") dj = dj ",\"pbuf\":" PBJ
		if (F_moved[f] > 0) dj = dj ",\"moved\":" (F_moved[f] + 0)
		if (F_tailcut[f] > 0) dj = dj ",\"tailcut\":" (F_tailcut[f] + 0)
		if (F_gpause[f] > 0) dj = dj ",\"gpause\":" (F_gpause[f] + 0)
		if (hab >= 0.01) dj = dj ",\"cadence\":" r2(100 * hab)
		if (QM != "") dj = dj ",\"qm\":" QM
		if (PS["outside"] != "") dj = dj ",\"outside\":" js(PS["outside"])
		if (HOPJ != "") dj = dj ",\"hopstats\":" HOPJ
		if (NETJ != "") dj = dj ",\"net\":" NETJ
		if (PS["hop_note"] != "") dj = dj ",\"hopnote\":" js(PS["hop_note"])
		dj = dj ",\"marks\":["
		for (i = 1; i <= M_n[f] + 0; i++) dj = dj (i > 1 ? "," : "") "{\"t\":" M_t[f, i] ",\"k\":" js(M_kind[f, i]) ",\"x\":" js(M_txt[f, i]) "}"
		dj = dj "],\"trace\":["
		for (i = 1; i <= TRN; i++) dj = dj (i > 1 ? "," : "") js(TR[i])
		dj = dj "],\"t0\":" (F_ft0[f] + 0) ",\"tl_d\":["
		for (i = 1; i <= FT_n[f] + 0; i++) dj = dj (i > 1 ? "," : "") (FT_d[f, i] + 0)
		dj = dj "],\"tl_u\":["
		for (i = 1; i <= FT_n[f] + 0; i++) dj = dj (i > 1 ? "," : "") (FT_u[f, i] + 0)
		dj = dj "],\"tl_p\":["
		for (i = 1; i <= FTP_n[f] + 0; i++) dj = dj (i > 1 ? "," : "") (FT_p[f, i] + 0)
		dj = dj "]}"
		df = DD "/" int(F_first[f]) ".json"
		print dj > df; close(df)
	}

	if (REPLAY && BI[f, "far"] + BI[f, "near"] + BI[f, "lan"] > 0) print "BLAME far " bf " " (BIB[f, "far"] + 0) "/" (BI[f, "far"] + 0) " against " (BOB[f, "far"] + 0) "/" (BO[f, "far"] + 0) ", near " bn " " (BIB[f, "near"] + 0) "/" (BI[f, "near"] + 0) " against " (BOB[f, "near"] + 0) "/" (BO[f, "near"] + 0)
	if (REPLAY) printf "%s", rep
	else {
		printf "%s", rep > (RUN "/last.txt"); close(RUN "/last.txt")
		system("cat " RUN "/probe." F_sid[f] "/trace >> " RUN "/last.txt 2>/dev/null")
	}
	print "END " F_sid[f] " " ip " overall=" overall " rating=" rating " code=" code

	# --- follow-up actions
	if (!REPLAY) {
		note = "Match on " ip (loc != "" ? " (" loc ")" : "") ": " overall "/100 " grade(overall) ". " vtext
		gsub(/'/, "", note)
		system("rm -rf " RUN "/probe." F_sid[f])
		system(SELF " _after '" note "' " overall " &")
	}
	if (AUTOBLOCK && reliable && isgame(F_rport[f], ip) && (ip in REP_n) && REP_n[ip] >= ABMATCHES) {
		avg = REP_sum[ip] / REP_n[ip]
		if (avg < ABSCORE) {
			print "AUTOBLOCK " ip " avg=" int(avg)
			if (!REPLAY) system(SELF " block " ip " auto 'rated " int(avg) " over " REP_n[ip] " matches' >/dev/null 2>&1 &")
		}
	}
}

# ---------------------------------------------------------------- live status

function jnum(x) { return (x == "-" || x == "") ? "null" : r2(x) }
function jn2(x) { return (x == "-" || x == "") ? "null" : r2(x) }
function tnum(x) { return (x == "-" || x == "") ? "n/a" : r2(x) }
function js(x) { return "\"" clean(x) "\"" }

function write_status(now,    f, kd, ku, first, n, i, j, s, txt, sf, tf, g, line, ga, loc, cand, ip, start, cnt, pf, pv) {
	sf = RUN "/www/status.json.tmp"; tf = RUN "/status.txt.tmp"
	first = 1; cand = 0; txt = ""
	if (!SINCE) SINCE = now
	s = "{\"ts\":" now ",\"since\":" SINCE ",\"sessions\":["
	for (f in F_seen) {
		if (!F_active[f]) { if (F_good[f] > 0) cand++; continue }
		kd = f SUBSEP "D"; ku = f SUBSEP "U"; ip = F_rip[f]
		if (F_geo[f] == "") {
			g = RUN "/probe." F_sid[f] "/geo"
			if ((getline line < g) > 0) F_geo[f] = line
			close(g)
		}
		pf = RUN "/probe." F_sid[f] "/far.last"; pv = ""
		if ((getline pv < pf) > 0) F_ping[f] = pv
		close(pf)
		if (F_ping[f] != "" && F_ping[f] != "x") F_pavg[f] = (F_pavg[f] > 0) ? F_pavg[f] * 0.97 + F_ping[f] * 0.03 : F_ping[f] + 0
		# the first hop inside the ISP, pinged all through the match: live, it tells a line fault from a route fault
		pf = RUN "/probe." F_sid[f] "/near.last"; pv = ""
		if ((getline pv < pf) > 0) F_near[f] = pv
		close(pf)
		if (F_near[f] != "" && F_near[f] != "x") F_navg[f] = (F_navg[f] > 0) ? F_navg[f] * 0.97 + F_near[f] * 0.03 : F_near[f] + 0
		pf = RUN "/probe." F_sid[f] "/lan.last"; pv = ""
		if ((getline pv < pf) > 0) F_lanp[f] = pv
		close(pf)
		ping_in(f, "far", now, F_ping[f]); ping_in(f, "near", now, F_near[f]); ping_in(f, "lan", now, F_lanp[f])
		i = (F_tpn[f] % TL); F_tpn[f]++
		TP[f, i] = (F_ping[f] == "" || F_ping[f] == "x") ? -1 : F_ping[f] + 0
		TN[f, i] = (F_near[f] == "" || F_near[f] == "x") ? -1 : F_near[f] + 0
		if (FTP_n[f] < FTMAX) FT_p[f, ++FTP_n[f]] = TP[f, i]
		loc = ""; split("", ga)
		if (F_geo[f] != "") { split(F_geo[f], ga, "\t"); loc = clean(ga[3]) (ga[1] != "" ? ", " ga[1] : "") }
		if (!first) s = s ","
		first = 0
		s = s "{\"ip\":\"" ip "\",\"port\":" F_rport[f] ",\"device\":\"" F_lip[f] "\",\"age\":" int(now - F_first[f]) ",\"start\":" int(F_first[f]) ",\"game\":\"" gamename(F_rport[f], ip) "\"" ((F_early[f] == 2) ? ",\"early\":\"" F_earlytxt[f] "\"" : "")
		s = s ",\"loc\":\"" loc "\",\"org\":\"" clean(ga[7]) "\""
		s = s ",\"tick\":" jnum(L_rate[kd]) ",\"jit\":" jnum(L_jit[kd]) ",\"late\":" jnum(L_late[kd]) ",\"lost\":" jnum(L_lost[kd])
		s = s ",\"uprate\":" jnum(L_rate[ku]) ",\"upjit\":" jnum(L_jit[ku])
		s = s ",\"s_lost\":" ((S_ticks[kd] > 0 && isgrid(kd)) ? r2(100 * missing(kd) / (S_ticks[kd] + missing(kd))) : "null")
		s = s ",\"s_frz\":" (S_frz[kd] + 0) ",\"s_hitch\":" (S_frz[ku] + 0)
		s = s ",\"rep\":" (((ip in REP_n) && REP_n[ip] > 0) ? int(REP_sum[ip] / REP_n[ip]) : "null") ",\"repn\":" ((ip in REP_n) ? REP_n[ip] : 0)
		n = F_tln[f] + 0; cnt = (n < TL) ? n : TL; start = (n < TL) ? 0 : n % TL
		s = s ",\"tl_d\":["
		for (j = 0; j < cnt; j++) { i = (start + j) % TL; s = s (j ? "," : "") (TL_d[f, i] + 0) }
		s = s "],\"tl_u\":["
		for (j = 0; j < cnt; j++) { i = (start + j) % TL; s = s (j ? "," : "") (TL_u[f, i] + 0) }
		s = s "],\"ping\":" ((F_ping[f] == "" || F_ping[f] == "x") ? "null" : F_ping[f] + 0) ",\"pavg\":" r2(F_pavg[f] + 0) ",\"near\":" ((F_near[f] == "" || F_near[f] == "x") ? "null" : F_near[f] + 0) ",\"navg\":" r2(F_navg[f] + 0) ",\"tl_n\":[" tnl(f) "],\"tl_p\":["
		n = F_tpn[f] + 0; cnt = (n < TL) ? n : TL; start = (n < TL) ? 0 : n % TL
		for (j = 0; j < cnt; j++) { i = (start + j) % TL; s = s (j ? "," : "") (TP[f, i] + 0) }
		s = s "],\"marks\":["
		start = (M_n[f] > 8) ? M_n[f] - 7 : 1
		for (j = start; j <= M_n[f] + 0; j++) s = s (j > start ? "," : "") "{\"t\":" M_t[f, j] ",\"k\":\"" M_kind[f, j] "\",\"x\":\"" clean(M_txt[f, j]) "\"}"
		s = s "]}"
		txt = txt sprintf("LIVE  %s:%s  %s  %s\n", ip, F_rport[f], loc, clean(ga[7]))
		txt = txt sprintf("  in match %s   device %s   ping %s ms\n", fmtdur(now - F_first[f]), F_lip[f], ((F_ping[f] == "" || F_ping[f] == "x") ? "n/a" : F_ping[f]))
		txt = txt sprintf("  server: %s updates/s, jitter %s ms, late %s%%, missing %s%%, freezes %d\n", tnum(L_rate[kd]), tnum(L_jit[kd]), tnum(L_late[kd]), tnum(L_lost[kd]), S_frz[kd] + 0)
		txt = txt sprintf("  your PC: %s sends/s, jitter %s ms, hitches %d\n", tnum(L_rate[ku]), tnum(L_jit[ku]), S_frz[ku] + 0)
		if ((ip in REP_n) && REP_n[ip] > 0) txt = txt sprintf("  seen before: rated %d/100 over %d match(es)\n", REP_sum[ip] / REP_n[ip], REP_n[ip])
	}
	# when a game last measured its ping to many servers at once: what it chooses its servers from (0.47.6)
	s = s "],\"candidates\":" cand ",\"flows\":" NFLOW ",\"sweep\":" int(SW_t)
	if (FCH > 0 && FN_ok == 0 && FN_no > 0) s = s ",\"stuck\":{\"n\":" FN_no ",\"last\":" int(FN_last) ",\"since\":" int(FCH) ",\"game\":" js(FN_game) "}"
	s = s "}"
	if (txt == "") txt = "No match in progress. Watching " NFLOW " UDP flow(s).\n"
	# with nothing to show, refresh the files every five seconds, not every one: each refresh starts a shell.
	# The dashboard calls the service stopped only after twenty seconds of silence.
	if (first && cand == 0) { if (ST_idle && now - ST_last < 5) return; ST_idle = 1 } else ST_idle = 0
	ST_last = now
	print s > sf; close(sf)
	printf "%s", txt > tf; close(tf)
	system("mv -f " sf " " RUN "/www/status.json; mv -f " tf " " RUN "/status.txt")
}
