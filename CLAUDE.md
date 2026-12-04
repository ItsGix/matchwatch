# matchwatch: notes for whoever works on this next

matchwatch runs on an OpenWrt router and judges each online match: the game server, the route to it, the player's own line and their PC. It works from packet timing only. The one thing that alters game traffic is the ping buffer, off unless the owner sets it. Version 0.54.1.

## Layout

- `files/matchwatch`: the CLI and service (POSIX sh for BusyBox ash). Capture, probes, blocking, stay mode, lobby alert, share files, QoSmate check and fix, and `_action`, which runs the dashboard's buttons.
- `files/analyze.awk`: the engine. Reads `tcpdump -tt -n -q -l` lines plus `TICK` heartbeats, tracks flows, scores sessions, writes history and per-match detail JSON.
- `files/report.awk`: every report and JSON export built from `sessions.tsv` (history, servers, datacentres, regions, stay lookups, hours, recap, games).
- `files/matchwatch.config`: default settings, installed as `/etc/config/matchwatch`. The script's own defaults cover anything missing.
- `files/public.html`: shell page for the optional dashboard without login.
- `files/geofeeds.list`: hosting companies' published address-range lists (RFC 8805 geofeeds, and Amazon's own form), used by stay mode. `files/aws.list` gives Amazon's region codes a city; `files/cities.list` is every city of those lists already placed (made by `test/cityseed.py`).
- `files/*.list`: Vultr region ping hosts, countries and areas for stay mode, game labels by port.
- `luci-app-matchwatch/htdocs/luci-static/resources/matchwatch/dashboard.js` and `.css`: the dashboard, vanilla JS, hash routes (Live, Last match, Matches, Servers, Tools). One copy, two homes. Whoever hosts it passes in how to talk to the router (`T.get`, `T.act`), and it draws inside a shadow root so the LuCI theme and the dashboard cannot disturb each other's styling.
- `luci-app-matchwatch/htdocs/luci-static/resources/view/matchwatch/`: the LuCI pages. `dashboard.js` hosts the dashboard, reading data with `file.read` and running buttons through rpcd. `settings.js` is a native form on `/etc/config/matchwatch`.
- `luci-app-matchwatch/root/`: menu entry (Services, MatchWatch), permissions (`acl.d`), and the rpcd backend `luci.matchwatch` with two methods, `read` and `write`, so permissions can tell looking from changing. It calls `matchwatch _action`.
- `docs/`: the README's pictures, and `notes.md`: the history of every part, what was built, why, and what was seen (see Where the history is).
- `packs/`: community share files (game packs) and the format and acceptance rules for them. Not installed; people import what they choose.
- `bpf/`: the ping buffer's kernel program, installed as `files/pb.oct` (see The ping buffer, as it stands). `bpfasm.py` is a small eBPF assembler and ELF writer (there is no compiler on the owner's PC), `pb_prog.py` the program (`python bpf/pb_prog.py out.o`), `pb_test.py` runs its real bytecode in an interpreter against invented streams and compares what comes out with the ideal. The program stamps each packet of one stream with the time to send it (`skb->tstamp`) for an `fq` queue to honour: it keeps a grid of when each update is due, holds an on-time update for the whole buffer and a late one for less. Its settings are `.data` (beat and buffer in ns; either at 0 and it does nothing) and its state and counters `.bss`, which libbpf makes into two maps.
- `build.py`: bundles both directories into `dist/matchwatch-install.sh` (heredocs) and writes `dist/version` (the version and the installer's SHA-256). Run it after any change to either, and commit both: routers update from them.
- `test/`: traffic generator, the bench (`bench.py`: invented servers and lines with the truth known, see 0.50.0), the ping buffer's two test tools (`pbrig.py`, a stand-in stream for holding on a router with no game, and `pbcompare.py`, which compares a capture from both sides of the buffer), stand-ins for router tools, a test site serving the view-only dashboard, Playwright screenshots. `test/mockshots.py` makes `docs/*.png` from invented data with headless Edge or Chrome and Pillow; it needs no router or BusyBox.
- Privacy: the repository is public. Nothing from a real network goes in it: no real LAN, ISP or game server addresses, device names, match history or screenshots of real data. Tests and screenshots use the documentation ranges 192.0.2.0/24, 198.51.100.0/24 and 203.0.113.0/24. Commit with a GitHub no-reply address.

On the router: `/usr/bin/matchwatch`, `/usr/lib/matchwatch/`, `/etc/config/matchwatch` (settings), `/etc/matchwatch/` (`sessions.tsv`, `matches/*.json`, blocklist, stay, `games.local`, `regions.local`, `ratings.shared`, `favourites`, `share.undo/`), `/tmp/matchwatch/` (runtime; `www/` holds the JSON the dashboard reads), the LuCI files under `/www/luci-static/resources/` and `/usr/share/`. With the no-login page on, the service also creates `/www/matchwatch/` and `/www/cgi-bin/matchwatch-mark` at start, and removes them when it is off.

Settings: the script reads `/etc/config/matchwatch` through `config_get`. With `MW_CONF` set it sources that shell file instead, which is how the tests run it off-router. Versions before 0.10.0 kept settings in `/etc/matchwatch/config`; `matchwatch _migrate` (run by the init script) carries them over once and renames the file to `config.imported`. Saving in LuCI fires the init script's reload trigger, which restarts the service.

Slow tools: an rpcd call must answer within seconds, so the line test and route trace start in the background, print a job number, and write `linetest.json` or `trace.json` into `/tmp/matchwatch/www/`. The dashboard's `job()` polls that file until its `id` matches. Follow the same pattern for anything that takes more than a few seconds.

## Where the history is

[`docs/notes.md`](docs/notes.md) has a section for every feature and finding: what was built, why, what was tried and dropped, what was seen on a real router and what was not, and which figures are first guesses. It was in this file until 0.54.0 and had grown to 140 KB.

Read a part's section before changing that part (search the file for the function, file or setting name). When a change teaches something, write it there, with the version and the date. Add to this file only what applies to every change.

- Measuring and scoring a match: Unnamed ports (0.18.0); Reasons and grades (0.22.1); Hop-by-hop blame (0.27.0); Traffic that is not a match (0.34.2, 0.36.2); Extra packets are not updates (0.47.2); What an inspection found (0.47.3, 0.47.4); The end of a match is not part of it (0.47.5); An audit of the scores against the raw data (0.48.2, 0.48.3); A server's own rhythm (0.48.4 to 0.48.6); Faster servers, and whether timing is the right way (2 December 2026); Every stream read against its own normal (0.50.0); The first real matches on 0.50.0, and play that had already stopped (0.50.1, 0.50.2); A look over the router's own records (0.51.1); Signs of loss (0.46.0).
- Choosing servers: places, ping range and blocks: Whole ranges (0.20.0); Where each game plays (0.21.0); Single servers in the pool (0.23.0); Strict games (0.25.0); Ping range (0.35.0, 0.35.1); Relays (0.36.1); Why a ping range "bugs the game out" (0.47.6); Why the filter never steered Call of Duty (0.48.7); Said when it is seen, not by rule (0.48.8); The filter and the restart, looked into (2 December 2026); A change taken in two steps (0.51.0); More hosts in the geo-filter (0.52.0); A rehearsal of the filter on the router (0.52.1); Too far away to be inside a ping (0.53.0); Microsoft's servers are never turned away (0.54.1).
- Names of games: Which game (0.32.0 to 0.34.1); A game on Microsoft's servers is not Call of Duty (0.53.1); Renaming several matches at once (0.54.0).
- The ping buffer: The ping buffer (0.41.0 to 0.46.0).
- QoSmate: QoSmate match record (0.18.0); Match mode (0.30.0 to 0.38.6); Ports (0.33.0); QoSmate speed advice (0.37.0).
- The router around it: Updating (0.22.0); Update notice (0.26.0); The internet port after a restart (0.35.2); Service buttons (0.36.0); Why it stopped (0.38.4); The report (0.39.0); What the page showed, in the report (0.48.1); Running, whatever the clocks say (0.47.1); Surviving the router's own changes (0.47.7); The router's clock (0.48.0); The network during a match (0.37.0); The NAT check, UPnP and a port forward (0.37.0 to 0.37.4).
- The dashboard: Dashboard look (0.15.0); Servers page (0.29.0); The map (0.24.0); Early warning, the overlay and the proof card (0.38.0); The overlay, second design (0.38.2, 0.38.3); Three more parts of the overlay (0.40.0); The README (0.38.1, 0.47.0).
- Data: share files, favourites, removing: Share files (0.14.0); Favourites (0.15.0); Removing (0.17.0).
- Tests and releases: Four things from an outside review: tests, estimates, places, releases (0.49.0).

Most wanted on a real match, of the thirty or so things those sections mark as not yet seen:
- A ping range or places with a real game: set before the game opens, and changed while it is open (the two steps of 0.51.0, the distance rule of 0.53.0), and Rocket League with a filter (0.52.0).
- A match that really is rough: the early warning, the blame counts, hop-by-hop blame, and the network section with another device busy.
- Match mode switching the speeds around a real match.
- Anything at all on a second router: `opkg`, hardware that is not x86, no QoSmate.

## Rules drawn from the history

Each of these cost something to learn; the section named in brackets has the story.

Releases and installs:
- Routers install whatever `dist/` is on the `stable` branch (versions before 0.49.0 read `main`, so `main`'s must stay installable too). Never push a `dist/` that has not been installed on the test router first. A release is `stable` moved to a tested commit, with a tag `v<version>`.
- Before installing on the owner's router: `status.json` has `"sessions":[]` and `"candidates":0`, there is no `$RUN/stage`, and the log has no "Heading to" line in the last minute (a search for a match does not show in the status). Never during a match unless the owner says so.
- Bump `VERSION` (`files/matchwatch`), `BUILT` (`dashboard.js`) and the README's version together; `build.py` refuses otherwise.
- Run `python test/run_tests.py --quick` before every install. Read the diff of `test/expected/` before committing an `--update`.

Changing things:
- A new action goes into the rpcd backend's `READ` or `WRITE` list, and a looking action into the LuCI view's `READS` as well. Test a new button through `write` as well as `read`.
- Anything that takes more than a few seconds is a slow tool (above).
- Change a scoring formula, its `why_add` line and the README's table together. A change to scoring needs evidence (a capture or a replay) and a `gen.py` scenario or a promise in the bench. Figures the notes call first guesses are tuned against real matches only.
- `tl_d` and `tl_u` are the longest gap in each second, not lateness: anything that reads them takes the normal beat away first. `nom` is the beat in ms, not a rate.
- Whether a server's ping is known is written three times (`ping_known`, `est()` in `ranges_outside`, `est_ping` and `pool_in` in `report.awk`) and the distance functions twice (`GEO_AWK` in the script, `report.awk`). Change them together.
- After `games.list`: `test/label_test.py`. After `bpf/`: `pb_test.py`, a new `pb.oct`, and a router's kernel to verify it. After a new hosting company's list: `test/cityseed.py`, with its answers read against the regions. Add only a list that has been opened and read.
- awk: never name a variable `FS`; keep large byte counts as strings until they are subtracted; anything that runs awk outside the script calls `busybox awk` itself.
- Strict games and the ping buffer fail open; match mode fails tight (QoSmate's own limits back). A stop of the service leaves nothing of any of them behind.
- QoSmate: its settings are read and never written; its port is `QWAN`, not `WAN_IF`; `mm.state` is never believed without reading the queues; say that QoSmate does the prioritising wherever that is described.
- Another package's settings are written only on a button with an undo (QoSmate's rules, UPnP, a firewall forward, the time servers). The owner's banIP limit was raised by hand at their word; other routers keep banIP's default of 25 ICMP packets a second, so pings are spaced out, never sent together.
- Nothing is fetched until the owner asks for it or switches it on. Storage stays well under 20 MB. Text that leaves the router for strangers (the report, share files, phone alerts) carries no addresses.

On the owner's router:
- Never `killall tcpdump`: it stops MatchWatch's own capture. End a test capture with `-c` or by its process number.
- With `MW_DATA` pointed at a copy, `stay`, `pingrange` and `ranges refresh` still reach the live firewall. `ranges list` prints and loads nothing. Setting a filter there is the owner's to do.
- From the shell, `matchwatch matchgame <start> <words>` takes every word as the name. How long a name holds can only be said through `matchwatch _action matchgame <start> <hours> "" "<name>"`.
- A test must not capture the output of `_probe_start`: its pings hold it open.
- Captures and match records copied off the router are never put in the repository.

What the owner has asked for:
- Show a design before building a look they have to live with.
- Offer the choice where there is one ("don't always auto decide for people").
- The README stays at about 710 lines: when a feature is added, cut as much as is written. Eight pictures, made by `test/mockshots.py`; another only for a feature worth a section at the top.
- Say plainly what was seen on a real router and what was not.

## Rules that have bitten already

- After the first real update the owner saw the old dashboard until logging out and in: the browser kept its stored `dashboard.js` and `.css`, whose addresses never changed. Now the LuCI view and the no-login page ask for both with `?v=<version>`, and the dashboard compares its own `BUILT` with `info.json`'s version every fetch; on a difference it refetches its files with `cache: "reload"` and reloads once (`versionSeen`, guarded by `sessionStorage`). Bump `BUILT` with `VERSION`; `build.py` refuses to build otherwise. The LuCI view file itself is loaded by LuCI and cannot be stamped, so keep it small and change it rarely.
- The dashboard fetches everything every fifteen seconds but redraws a page only when the data has changed (`sigNow`). Redrawing regardless made the Servers page flicker, and a block filled in by a later fetch shifted everything under it. Anything a page shows must be loaded in `loadAll`, not fetched inside the page function.
- The `blocked` set applies to every device, which is fine for single servers. Whole ranges from a hosting company must never go in it: they hold ordinary web sites. They go in `away`, which only refuses the gaming device's UDP, and nothing wider than a /12 or in private space is taken from a list.
- A range whose city cannot be placed is left alone when the pool has a city in it. Guessing would block the wrong region.

- Phone alerts are one short line with no addresses or host names; the full sentence goes to the log and the dashboard. The owner found five long turn-away alerts in a minute too much: a stay-mode turn-away only reaches the phone on `lobby_alert` 2, and lobby alerts are limited to one a minute.
- In `cmd_lobby` the stay decision comes before any ping or traceroute. Measuring first let the game join the server and then threw the player out.
- `stay_apply` keeps the stay blocks that are still outside the pool (placed by `geo.cache`). It once rebuilt them from the match history alone, which dropped every block made as the game tried a server never played on; changing the pool then let the game straight onto one of those.
- `stay_apply` never blocks the address block of a match in progress (read from `status.json`); `cmd_after` applies it once the match has ended.

- BusyBox awk only. No `cos`, `sqrt` or other maths functions (some builds lack them), no gawk extensions. Distances are compared squared with a cosine series. Since 0.47.7 the script calls BusyBox awk even when `/usr/bin/awk` is gawk (the `awk()` function at its top).
- A sum in the shell on a value read from a file (`$(( now - $(cat file) ))`) ends the whole script when the value is not a number, and in `run` or `cmd_after` that is the service or the export after a match. Pass such values through `mm_num` first (0.38.5 did so for the block list's end times, `regions.tsv`, the lock and busy files and `update.seen`); `fill_blocklist` skips a line whose end time is not a number. None of these was seen to happen.
- A sweep worth repeating after large changes (0.38.5): put a script called `awk` first on `PATH` that runs gawk and logs its standard error, replay the `gen.py` scenarios into a sandbox `DATA` with the engine patched to write history, run every command and `_export`, then load every JSON file with Python. gawk stops on faults BusyBox awk passes over (too few values for a format). Do not use `gawk --lint`: version 5.3 dies of an internal error in it. The sweep of 0.38.5 ran 58 commands and found nothing beyond the `regions_json` fault.
- BusyBox ash only. No bashisms. Test with `busybox ash -n` and `busybox awk`.
- Game traffic is the ground truth. Probe results (ping, traceroute-style UDP) only split blame; they never lower a score when the game's own packets arrived cleanly. Servers ration UDP probe replies, so unanswered ones are not loss.
- Scoring starts when steady traffic begins (`session_start` resets the accumulators). Games often handshake, wait about 30 s, then start the stream.
- PC send rate follows frame rate, so only pauses over 100 ms are scored for the PC.
- tcpdump on the WAN port sees packets after the qdisc, so cake's `wash` shows DSCP 0. The QoSmate check relies on queue counters first.
- Voice chat must never be cut off. Stay mode, the lobby alert and auto-block act only on servers labelled as a game in `games.list` or `games.local` (`kindof`/`isgame` in the engine, `which_label`/`is_game_port` in reports). Voice streams (`kind` = `voice`) are not tracked at all: no session, no probes, no alerts. Unlabelled ports are tracked and rated but never blocked. `games.local` is read first, so naming a port or range makes it a game. The engine re-reads both files every 20 ticks.
- Labels are `name|ports|kind|hosts`, first match wins. `hosts` are words looked for in the server's isp, org and AS name; a label with hosts only matches once the lookup is in `geo.cache` (the engine asks with `matchwatch _geo <ip>`), and until then the stream falls through to later labels. This exists because ports overlap badly: Roblox and Discord voice share 50000-65535, Valorant sits inside Rocket League's range, Apex inside Call of Duty's. Reports only have org and the AS number, so give host-checked labels the AS number too (`roblox,as22697`). Put narrow and host-checked lines above wide ones. Never add a wide range without a host check: it turns every unknown stream in that range into a "game" that stay mode may block.
- Publishers' port lists mostly do not say whether a port is the server's or the player's, and many are missing. `games.list` marks lines without a publisher source as unconfirmed. Do not add a game from memory; find a source.
- The lobby alert needs a game-labelled port and one of two more things: the matching label is host-checked and the server's host matches (`hostgame`, since 0.28.0, at the owner's request so filtering works from a game's first server as Geomate's does), or the port or /24 carried an earlier match (`KPORT`, `K24`). Never drop the second test for labels known by port alone: game port ranges are wide (30000-45000), and calls and peer-to-peer traffic use ports inside them, so with stay mode on that would block non-game servers. A patch once dropped it for everything. While a host lookup is pending the check is put off (`hostpending`, up to 400 packets) rather than decided on a later port-only label. A port-only server left alone this way is passed to `matchwatch _unseen` (0.28.1), which blocks nothing: if the server is outside the pool it writes a `lobby.json` with `strictname`, so the Live page says it was let through and offers to make that game strict. A match played on a server outside the pool carries `outside` in its detail (`allowed`, `port`, `host` or `unnamed`, worked out in `_probe_stop`), and the report opens with why it was not turned away (0.28.2). The pictures use real game titles with the ports from `games.list`, at the owner's request; hosts and addresses stay invented.
- Share files come from strangers. Import must never be able to block a server or widen what counts as a game without a check: ratings from others are display only (`ratings.shared` is never read by auto-block or stay mode), a game label over 2000 ports wide needs hosts, host words need three characters, settings are a fixed list of numeric keys with ranges (never `autoblock`, `ntfy_url`, `device_ip`, `only_filter`), and region hosts must be names, not addresses. Export must never include the device, LAN or ISP addresses, or match times.
- `matchwatch game name <port or lo-hi> <name> [hosts] [voice]` and `game remove` are the only writers of hand-made labels (actions `gamename`, where `region` carries the host words and `days` = 1 means not a game, and `gamedel`). They refuse a range over 2000 ports with no host words, the same rule as imports.
- A name given by hand goes at the top of `games.local` so it beats an imported label covering the same port; imported labels are appended.
- A patch script once emptied `files/matchwatch` by opening it for writing before reading. Check file sizes after scripted edits.
- Python run from a Git Bash heredoc turns `\\n` inside its strings into real newlines. Write patch scripts to a file and run the file.
- Unix line endings everywhere. On Windows, Python writes CRLF by default and Git for Windows checks files out with CRLF; either breaks every script on the router. `.gitattributes` forces LF and `build.py` writes LF. To count carriage returns in Git Bash use `tr -cd '\r' < file | wc -c`: `grep -c $'\r'` there matches every line, which once made clean files look broken.
- The NAT check and the speed advice answered "unknown action" in the owner's browser on the day they shipped (fixed in 0.37.1). Which rpcd method a button uses is decided in the LuCI view (`READS` in `view/matchwatch/dashboard.js`), a second list beside `READ` in the rpcd backend, and the two new actions were only in the backend's. Testing with `ubus call luci.matchwatch read` went straight past the view and passed. The backend's `write` method now accepts the read actions too, so a missing entry, or a browser holding an old copy of the view, no longer breaks a button; still add a new looking action to both lists, and test a new button through `write` as well as `read`.
- A LuCI session gets its permissions at login. After installing the app, an already logged-in browser must log out and in before Services, MatchWatch appears or its buttons work.
- The router's BusyBox `nc` has no `-l` or `-w`, and `uclient-fetch --post-data` sends chunked bodies. To exercise the backend from the router's shell use `ubus call luci.matchwatch read '{"action":"doctor"}'`.

## Testing

`python test/run_tests.py` runs everything below that can run without a router; do that first. With `--quick` (4 December 2026, after the owner asked whether a page change really needed the whole run, five to ten minutes) a slow group is left out when every file it reads is as it was when the group last passed: the engine (the replays and the bench, most of the run: `analyze.awk`, `games.list`, `gen.py`, `bench.py`, the expectations and the awk in use), the script (`filter_test.py`, `probe_test.py`, `label_test.py`: everything in `files/` and `test/stub/`) and the ping buffer's program (`bpf/`, `pb.oct`). The hashes are kept in `test/.passed`, which git ignores, written only by a run with no failure; the runner itself is in every hash, so changing it runs everything once more. A group whose inputs changed runs as always, so `--quick` is safe to use every time; what it skipped is printed, and the last line names it. GitHub runs everything on every push. A new slow test goes into a group with all it reads, or runs every time. It includes `test/filter_test.py` (the script's filter commands against a stand-in firewall, 0.51.0), `test/probe_test.py` (0.51.1) and `test/label_test.py` (0.53.1).

```
python3 test/gen.py good | busybox awk -v REPLAY=1 -v DATA=/tmp/none -v RUN=/tmp/none -f files/analyze.awk
```

Scenarios: good, badserver, clump, badpc, frag, lobby, noise, fps, handshake, short, move, extras, extraslost, faster, peers, twomatches, lobbyrough, ending, gamepause, pcfreeze, cadence, cadencelost, windingdown, tick64, tick128, tick128lost, habitpause, habitlobby, playstop, playstop2, latefault, blameline and blameroute (with `-v PROBESUM=test/sum_blameclean.txt`), blameserver (`sum_blamelazy.txt`), stuck and unstuck (with `-v FCH=1 -v GAMES=files/games.list`), sweep (add `-v GAMES=files/games.list -v GEOF=test/geo_sweep.tsv`), relay (add `-v GAMES=files/games.list -v GEOF=test/geo_relay.tsv` and a `DATA` folder whose `sessions.tsv` has a match on port 44998 and which holds a `stay` or `pingrange` file), bursts (add `-v GAMES=files/games.list` and merge in `TICK <second>` lines; with `-v GEOF=test/geo_voice.tsv` as well it is a Discord call and nothing is recorded). `-v PROBESUM=test/sum_serverok.txt` supplies simulated probe results. `test/mksite.py build` then `serve` gives the view-only dashboard at `http://127.0.0.1:8770/matchwatch/`; `test/shots.py` screenshots it with Playwright. The buttons that change things run through LuCI and can only be tested on a router. Without BusyBox or dash to hand (a plain Windows machine, say), the shell files can still be syntax-checked by piping them to `ash -n /dev/stdin` on the router over SSH. Set `MW_CONF`, `MW_LIB`, `MW_RUN`, `MW_DATA`, `MW_SELF` to run the script off-router, with `test/stub` first on `PATH`.

## Proven on a real router (OpenWrt 25.12, QoSmate in cake diffserv3 mode)

Capture and scoring over several real matches, the UDP probe for servers that ignore ping, the live dashboard, the "I felt that" button, and the QoSmate queue-counter check.

The commands behind the dashboard buttons, each run and then undone: block and unblock (one address, a /24, until unblocked), refusal of bad and private addresses, datacentre block and unblock, stay mode with a city, a country, an area, a datacentre number and a city needing the online lookup, pool add, remove and replace, Measure now with real pings, the device picker with real DHCP leases and the service restart it triggers, the self-check. The nftables set is in its interval form.

0.10.0: the installer, the one-time settings import, the rpcd backend through `ubus call` (checks, block and unblock, stay on and off, refusal of a changing action through `read`, rejection of shell characters in arguments), `file.read` of the data files, and the no-login page.

Phone alerts through ntfy and the match-started alert were seen working on a real phone on 12 November 2026. The same night the engine's lobby check fired on a real Call of Duty lobby (a `LOBBY` line in `engine.log`, confirmed by the owner as a Call of Duty lobby). Stay mode turned away five real Call of Duty servers in a row on 12 November 2026 while the owner stayed on places abroad (whether the game then offers a server inside the pool is the game's choice and was not seen). The owner has used the LuCI dashboard pages daily since 0.15.0, including the Servers, Matches and Tools pages and their buttons.

## Not yet run on a real router

The Settings page's Save & Apply restarting the service. The lobby alert's message reaching the Live page or the phone (it only goes to the phone when the server is far or badly rated), the QoSmate check during a match on this version. From 0.18.0: the unnamed-port filter on a real stream, and the "QoSmate in this match" section as drawn in a browser (the match of 12 November 2026 has its `qm` record, and its alert read "Match started: United Kingdom, 4 ms.").

The QoSmate fix and unfix buttons. Note that fix adopts rules named `Game_Outbound` and `Game_Inbound` (made from commands an older version printed) by renaming them, so unfix afterwards deletes them and leaves the game unprioritised.

## Agreed next steps

1. Play a match on a real router to prove what is left in the list above.
2. Check the LuCI pages in a browser, then package the app (below).
3. Match mode exists since 0.30.0. Still to do: see a real match switch it, with the owner's chosen speeds.
4. Hop-by-hop blame exists since 0.27.0. Still to do: see it name a stop in a real rough match, and tune the 4 ms and 5% lines against real routes.
5. A voice chat check (Discord, in-game voice) rated like matches. Discord voice is labelled and protected from blocking since 0.12.0; a verdict worded for calls rather than matches is still to do.
6. Share files exist since 0.14.0. Still to do: real game packs in `packs/` (each needs a source), a way to add a region ping host without editing `regions.local` by hand, and showing shared ratings on the Servers page beside your own.
7. Packaging and a write-up for the OpenWrt forum. The licence is GPL-3.0-or-later since 0.31.1 (`LICENSE`, byte for byte the text QoSmate ships; the owner chose to match QoSmate). New source files get the SPDX line and the copyright line the others carry; Leaflet keeps BSD 2-Clause.
8. Later, once there is a better answer for uploads: a community list of game names by port and host, and of where each game's servers are, that routers fetch daily. The owner will not host a server. Fetching from this repository is easy; the open question is how contributions arrive without a shared secret in a public script (the idea so far: a Contribute button opening a pre-filled GitHub issue, merged by a GitHub Action with the share-file checks). A community name must be port plus host, agreed by several contributors, rank below the owner's names and the built-in list, and never drive blocking by default. Not to be built until the owner asks.

## Lines not to cross

No faking a bad connection or otherwise feeding false data to matchmaking to get easier opponents. The ping buffer is the one agreed exception to showing a game anything but the true line: it holds a match's port while the match is on, for the sake of an even stream, and says so wherever it is described. It must never be extended to the pings a game uses between matches to choose where to play. Choosing or refusing servers by location and measured quality is fine; it is what a geo-filter does.
