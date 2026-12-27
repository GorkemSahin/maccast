# Reads trace files written with --trace and prints the time of each step and every stutter.
# Usage: python3 trace.py file.csv   (H=20 lists the first 20 stutters)
import os, sys
for f in sys.argv[1:]:
    R=[list(map(float,l.split(','))) for l in open(f) if l.strip()]
    t0=R[0][1]; R=[r for r in R if r[1]-t0>3000]
    q=lambda v,p: sorted(v)[min(len(v)-1,int(len(v)*p))] if v else 0
    st=lambda n,v: print(f"  {n:9} p50 {q(v,.5):6.1f} p95 {q(v,.95):6.1f} p99 {q(v,.99):6.1f} max {max(v):6.1f}")
    print(f.split('/')[-1],'sent',len(R),'KB/frame p50 %.0f max %.0f'%(q([r[6] for r in R],.5)/1e3,max(r[6] for r in R)/1e3))
    st('source dt',[b[1]-a[1] for a,b in zip(R,R[1:])]); st('encode',[r[2]-r[1] for r in R if r[2]]); st('network',[r[3]-r[2] for r in R if r[3]]); st('decode',[r[4]-r[3] for r in R if r[4]]); st('present',[r[5]-r[4] for r in R if r[5]]); st('total',[r[5]-r[1] for r in R if r[5]])
    D=sorted([r for r in R if r[5]],key=lambda r:r[5]); h=[]
    for a,b in zip(D,D[1:]):
        step=b[0]-a[0]; ref=round((b[5]-a[5])/16.667)
        if step!=1 or ref!=1: h.append((b,step,ref))
    M=1200; lost={}
    for r in R:
        if not r[5]: lost.setdefault(r[0],0); lost[r[0]]=max(lost[r[0]],r[6])
    vis=[]
    for i,(a,b) in enumerate(zip(D,D[1:])):
        step=b[0]-a[0]; ref=round((b[5]-a[5])/16.667); nx=D[i+2] if i+2<len(D) else b
        if ref>1 and b[6]>=M or step>1 and any(lost.get(k,M)>=M for k in range(int(a[0])+1,int(b[0]))) or step==0 and a[6]>=M and nx[6]>=M: vis.append((b,step,ref))
    print(f"  VISIBLE hitches (while the picture moves): {len(vis)}, moving time {sum(r[6]>=M for r in R)/60:.0f}s; at",[round((v[0][1]-t0)/1000,1) for v in vis][:20])
    dur=(D[-1][5]-D[0][5])/1000
    print(f"  HITCHES {len(h)} in {dur:.0f}s = {len(h)/dur*60:.0f}/min; repeats {sum(1 for x in h if x[1]==0 or x[2]>1)}, jumps {sum(1 for x in h if x[1]>1)}")
    for r,s,v in h[:int(os.environ.get("H","14"))]: print(f"    t={(r[1]-t0)/1000:6.2f}s step {s:.0f} refreshes {v} enc {r[2]-r[1]:5.1f} net {r[3]-r[2]:5.1f} dec {r[4]-r[3]:5.1f} pres {r[5]-r[4]:5.1f} {r[6]/1e3:4.0f}KB")
