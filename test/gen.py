#!/usr/bin/env python3
"""Generate tcpdump-like lines simulating game traffic. usage: gen.py scenario"""
import random, sys
random.seed(7)
PC="192.168.1.50"; SRV="203.0.113.128"; T0=1794320000.0
def line(t,src,sp,dst,dp,ln): return (t,f"{t:.6f} IP {src}.{sp} > {dst}.{dp}: UDP, length {ln}")
def stream(out, up, hz, dur, jit=0.0003, loss=0.0, freezes=(), clump=None, per_tick=1, start=0.0, stalls=(), srv=SRV, sport=30120, lport=3074):
    """clump=(period_s, hold_s): every period, packets are held for hold_s then released together"""
    n=int(dur*hz)
    for i in range(n):
        ts=start+i/hz
        if any(a<=ts<a+d for a,d in freezes): continue      # server sent nothing
        if any(a<=ts<a+d for a,d in stalls): continue       # PC sent nothing
        if random.random()<loss: continue
        arr=ts+abs(random.gauss(0,jit))
        if clump:
            ph=ts%clump[0]
            if ph<clump[1]: arr=ts-ph+clump[1]+random.random()*0.0002
        for p in range(per_tick):
            t=T0+arr+p*0.00005
            if up: out.append(line(t,PC,lport,srv,sport,random.randint(60,120)))
            else:  out.append(line(t,srv,sport,PC,lport,random.randint(200,900)))
sc=sys.argv[1]; out=[]
if sc=="good":
    stream(out,False,60,180); stream(out,True,60,180)
elif sc=="badserver":
    stream(out,False,60,180,jit=0.004,loss=0.02,freezes=[(40,0.25),(90,0.2),(140,0.3)]); stream(out,True,60,180)
elif sc=="clump":
    stream(out,False,60,180,clump=(2.0,0.08)); stream(out,True,60,180)
elif sc=="badpc":
    stream(out,False,60,180); stream(out,True,60,180,jit=0.002,stalls=[(x,0.15) for x in range(10,180,10)])
elif sc=="frag":
    stream(out,False,60,180,per_tick=2,loss=0.03); stream(out,True,60,180)
elif sc=="lobby":
    stream(out,False,10,40); stream(out,True,10,40)
    stream(out,False,60,120,start=40); stream(out,True,120,120,start=40,jit=0.0002)
elif sc=="noise":
    stream(out,False,60,120); stream(out,True,60,120)
    stream(out,False,50,120,srv="162.159.130.234",sport=50004,lport=51000,jit=0.003)  # voice-like
    stream(out,True,50,120,srv="162.159.130.234",sport=50004,lport=51000,jit=0.003)
    for i in range(300): out.append(line(T0+i*0.4,PC,40000+i,"8.8.4.4",9999,40))        # scatter
elif sc=="fps":
    stream(out,False,21,180,jit=0.0014); stream(out,True,146,180,jit=0.002,loss=0.2,stalls=[(60,0.5),(100,0.12)])
elif sc=="handshake":
    stream(out,False,2,3); stream(out,True,2,3)
    stream(out,False,21,200,start=32.6,jit=0.001); stream(out,True,89,200,start=32.6,jit=0.003)
elif sc=="move":
    # a match that the game moves to a second address on the same ports after a minute, each route sending a
    # few packets while the other carries the match. One match should come out, with "moved":1
    A="203.0.113.128"; B="203.0.113.9"
    stream(out,False,21,60,jit=0.001,srv=A); stream(out,True,60,60,srv=A)
    stream(out,False,21,60,jit=0.001,srv=B,start=60); stream(out,True,60,60,srv=B,start=60)
    for i in range(40):
        out.append(line(T0+0.7+i*1.5,B,30120,PC,3074,60)); out.append(line(T0+60.7+i*1.5,A,30120,PC,3074,60))
elif sc=="sweep":
    # a game measuring its ping to twenty datacentres inside a second and a half, then, half a minute later,
    # reaching for the one server it will play on. Run with -v GAMES=files/games.list -v GEOF=test/geo_sweep.tsv
    for i in range(20):
        s=f"198.51.100.{10+i}"; p=30002+i*610
        for j in range(4):
            out.append(line(T0+5+i*0.06+j*0.3,PC,3074,s,p,48)); out.append(line(T0+5.02+i*0.06+j*0.3,s,p,PC,3074,48))
    stream(out,False,10,20,start=40,srv="198.51.100.200",sport=44998); stream(out,True,10,20,start=40,srv="198.51.100.200",sport=44998)
elif sc=="relay":
    # a game reaching for a server, with a few packets to its relay on the same port beside it. Run with
    # -v GAMES=files/games.list -v GEOF=test/geo_relay.tsv and a DATA folder whose sessions.tsv has a match on port 44998
    for j in range(8):
        for s in ("203.0.113.9","203.0.113.60"):
            out.append(line(T0+5+j*1.5,PC,3074,s,44998,90)); out.append(line(T0+5.02+j*1.5,s,44998,PC,3074,76))
elif sc=="bursts":
    # video from a content network on a port nobody has named: eleven seconds every minute, five times over.
    # With -v GEOF=test/geo_voice.tsv the same stream is a Discord call on Cloudflare, and is left alone.
    for b in range(5):
        stream(out,False,400,11,start=5+b*60,srv="203.0.113.77",sport=19298,lport=54268); stream(out,True,20,11,start=5+b*60,srv="203.0.113.77",sport=19298,lport=54268)
elif sc in ("extras","extraslost","faster"):
    # extras: a server on a steady 21 updates a second, two packets each, that for half of every minute also
    # sends single small packets at any point of its beat (seen from a Call of Duty server in the United
    # States). Nothing is missing, and the engine should say so and put "extra" in the detail.
    # extraslost: the same with 3% of updates really lost, which must still be counted.
    # faster: a server that really doubles its rate after a minute, which must be judged at the new rate.
    if sc=="faster":
        stream(out,False,21,60,jit=0.001); stream(out,False,42,180,jit=0.0005,start=60,loss=0.03)
    else:
        stream(out,False,21,240,jit=0.0015,per_tick=2,loss=0.03 if sc=="extraslost" else 0.0)
        for b in (30,90,150,210):
            for i in range(600): out.append(line(T0+b+random.random()*30,SRV,30120,PC,3074,random.randint(200,600)))
    stream(out,True,60,240)
elif sc=="peers":
    # not a match: eight peers on one port, each sending for forty seconds and then going quiet, with a few
    # packets from the others all the while (a torrent). It must not come out as one match that moved seven times.
    for p in range(8):
        s=f"198.51.100.{10+p}"
        stream(out,False,40,40,start=p*40,jit=0.004,srv=s,sport=51413,lport=51413); stream(out,True,20,40,start=p*40,srv=s,sport=51413,lport=51413)
        for i in range(160): out.append(line(T0+random.random()*320,s,51413,PC,51413,random.randint(60,300)))
elif sc=="twomatches":
    # two servers on the same two ports at once, the first stalling for 0.6 s: two matches, neither swallowing the other
    stream(out,False,30,120,jit=0.001,freezes=[(60,0.6)]); stream(out,True,60,120)
    stream(out,False,30,100,jit=0.001,start=20,srv="203.0.113.9"); stream(out,True,60,100,start=20,srv="203.0.113.9")
elif sc=="lobbyrough":
    # a steady 20 a second in the lobby, then a rough 60 a second for the match: the lobby's beat must not turn
    # two packets in three into "extras" and the match into a clean one
    stream(out,False,20,60,jit=0.001); stream(out,False,60,240,jit=0.005,loss=0.05,start=60); stream(out,True,60,300)
elif sc=="ending":
    # a clean five-minute match whose server stalls six times in its last four seconds, after
    # which the game sends twelve seconds from another address on the same ports (the next lobby) and stops.
    # The ending must not be scored: no freezes, and "tailcut" in the detail.
    stream(out,False,21,305,jit=0.001,per_tick=2,freezes=[(300+i*0.7,0.15) for i in range(6)])
    stream(out,False,21,12,jit=0.001,per_tick=2,start=305.5,srv="203.0.113.9"); stream(out,True,60,318)
elif sc=="gamepause":
    # a clean ten-minute match in which the game pauses twice, as it does when a round changes or the match
    # ends: the server at a quarter of its rate for two seconds, both sides silent for a second and a half,
    # the quarter rate again. Nothing is at fault, so no freezes, no pauses for the PC, and "gpause":2.
    fz=[]; st=[]
    for t0 in (200,400):
        fz += [(t0+i*0.19,0.15) for i in range(10)] + [(t0+1.9,1.5)] + [(t0+3.4+i*0.19,0.15) for i in range(8)]
        st += [(t0+1.9,1.5)]
    stream(out,False,21,600,jit=0.001,per_tick=2,freezes=fz); stream(out,True,60,600,stalls=st)
elif sc in ("habitpause","habitlobby"):
    # A server with a habit of leaving slots empty (65 a second, one in ten empty, never two together), and
    # something that takes windows back or starts the count again. Nothing is missing in either.
    #   habitpause  the game pauses five times in ten minutes: the windows taken back take their evidence too
    #   habitlobby  after two and a half minutes the server changes to a plain 20 a second: what was habit
    #               before the change stays habit
    dur=600 if sc=="habitpause" else 152.5
    gp=[100,220,340,460,560] if sc=="habitpause" else []
    t=0.0; last=-9; i=0
    while t<dur:
        if any(a<=t<a+1.5 for a in gp): pass
        elif i-last>=3 and random.random()<0.125: last=i
        else: out.append(line(T0+t+abs(random.gauss(0,0.0004)),SRV,30120,PC,3074,random.randint(80,250)))
        i+=1; t+=1/65.0
    if sc=="habitlobby": stream(out,False,20,150,start=152.5,jit=0.0005)
    stream(out,True,60,600 if sc=="habitpause" else 302,stalls=[(a,1.5) for a in gp])
elif sc in ("playstop","playstop2","latefault"):
    # A clean five minutes at 60 a second each way, then the last twenty seconds: a server wait of 150 ms and
    # a PC pause of 130 ms, and the same again ten seconds on. What differs is the size of what the PC sends.
    #   playstop   it shrinks by a fifth at the first of them, as it does when a match is over and there are
    #              no more inputs to send (seen: Rocket League): play had stopped, and none of it is scored
    #   playstop2  the PC's packets hardly change, but the server's halve (seen on another server)
    #   latefault  it stays as it was: the player was still playing, and every one of them counts
    for i in range(int(300*60)):
        t=i/60.0
        if not any(a<=t<a+0.15 for a in (280,290)): out.append(line(T0+t+abs(random.gauss(0,0.0003)),SRV,30120,PC,3074,random.randint(140,160) if (t<280 or sc=="latefault") else random.randint(70,80)))
        if not any(a<=t<a+0.13 for a in (280.02,290.02)): out.append(line(T0+t+0.004,PC,3074,SRV,30120,random.randint(80,90) if (t<280 or sc=="latefault") else (random.randint(76,82) if sc=="playstop2" else random.randint(66,70))))
elif sc=="pcfreeze":
    # the PC really stops sending for a second while the server carries on: that is the PC, and must still count
    stream(out,False,21,300,jit=0.001,per_tick=2); stream(out,True,60,300,stalls=[(100,1.0),(200,1.2)])
elif sc in ("cadence","cadencelost"):
    # cadence: a server on a clock of 65 a second that leaves one slot in eleven empty, never two in a row
    # (seen from a Rocket League server). Nothing is missing; the detail carries "cadence".
    # cadencelost: 60 a second with 9% of updates really lost, at random, so now and then two in a row:
    # that is loss and must be counted as it always was.
    if sc=="cadence":
        t=0.0; last=-9; i=0
        while t<240:
            if i-last>=2 and random.random()<0.10: last=i
            else: out.append(line(T0+t+abs(random.gauss(0,0.0004)),SRV,30120,PC,3074,random.randint(80,250)))
            i+=1; t+=1/65.0
    else: stream(out,False,60,240,loss=0.09)
    stream(out,True,60,240)
elif sc=="windingdown":
    # a clean five-minute match whose server stalls twice in its last four seconds and then stops, with no
    # move of address, and whose PC pauses once in the same seconds: the match ending, so nothing is counted
    stream(out,False,60,300,jit=0.0005,freezes=[(296.0,0.17),(298.2,0.15)]); stream(out,True,60,300,stalls=[(298.5,0.3)])
elif sc in ("stuck","unstuck"):
    # stuck: after a change of filter (run with -v FCH=1 and -v GAMES=files/games.list) a game reaches for eight
    # servers on its port, six packets each, and none answers: the engine should end with "STUCK".
    # unstuck: the same, then a ninth server that answers and carries a match: no "STUCK".
    for i in range(8):
        for j in range(6): out.append(line(T0+5+i*4+j*0.5,PC,3074,f"198.51.100.{20+i}",44998,60))
    if sc=="unstuck":
        stream(out,False,21,90,start=40,srv="203.0.113.9",sport=44998,jit=0.001); stream(out,True,60,90,start=40,srv="203.0.113.9",sport=44998)
elif sc in ("tick64","tick128","tick128lost"):
    # Faster servers than any seen on a real router (the rates usually quoted for Counter-Strike 2 and
    # Valorant). Clean streams with a home line's jitter must not read as missing updates, where a late
    # packet's gap is nearly two beats; and 2% really lost at 128 a second must still read as 2%.
    hz=64 if sc=="tick64" else 128
    stream(out,False,hz,300,jit=0.0004,loss=0.02 if sc=="tick128lost" else 0.0); stream(out,True,hz,300)
elif sc in ("blameline","blameserver","blameroute"):
    # Whose fault, by when. The same stream each time: a server sending 21 updates a second whose updates
    # stall for 150 ms every twenty seconds. What differs is the pings (PING lines, as the service would read
    # them, written two and a half seconds ahead as the engine runs that far behind):
    #   blameline    pings to the provider's first hop and to the server are 60 ms slow in those seconds
    #                (run with sum_blameclean: by their sums both look perfect) -> the line
    #   blameserver  both stay steady, but the first hop ignores one ping in twelve all match long
    #                (sum_blamelazy: by its sums the line looks bad) -> the server, the line not counted
    #   blameroute   only pings to the server are slow in those seconds (sum_blameclean) -> the route
    stalls=[20+i*20 for i in range(11)]
    stream(out,False,21,240,jit=0.001,per_tick=2,freezes=[(a,0.15) for a in stalls]); stream(out,True,60,240)
    for T in range(1,240):
        hit=any(0<=T-a<=2 for a in stalls)
        near="%.1f"%(3.9+random.random()*0.4+(60 if (hit and sc=="blameline") else 0))
        if sc=="blameserver" and random.random()<0.085: near="x"
        far="%.1f"%(7.4+random.random()*0.6+(60 if (hit and sc!="blameserver") else 0))
        out.append((T0+T-2.5,"PING near %d %s"%(T0+T,near))); out.append((T0+T-2.5,"PING far %d %s"%(T0+T,far)))
elif sc=="short":
    stream(out,False,60,22); stream(out,True,60,22)
out.sort()
for _,l in out: print(l)
