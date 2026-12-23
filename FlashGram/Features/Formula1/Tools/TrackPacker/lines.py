# RUN: python3 -I lines.py <out.json> [key]  - smooth closed centre lines (metres) from raw laps
import json,math,os,sys
from datetime import datetime
D=os.path.join(os.path.dirname(os.path.abspath(__file__)),'raw')
P=lambda s: datetime.fromisoformat(s).timestamp()
IDS={10:'au-1953',49:'cn-2004',46:'jp-1962',151:'us-2022',23:'ca-1978',22:'mc-1929',15:'es-1991',19:'at-1969',2:'gb-1948',7:'be-1925',4:'hu-1986',55:'nl-1948',39:'it-1922',153:'es-2026',144:'az-2016',61:'sg-2008',9:'us-2012',65:'mx-1962',14:'br-1940',152:'us-2023',150:'qa-2004',70:'ae-2009',12:'my-1999',63:'bh-2002',149:'sa-2021',6:'it-1953'}
def load(f):
    p=os.path.join(D,f)
    r=json.load(open(p)) if os.path.exists(p) else []
    v=sorted((P(q['date']),q['x']/10,q['y']/10,q['z']/10) for q in r if q.get('x') is not None and (q['x'] or q['y']))
    o=[]
    for q in v:
        if not o or q[0]-o[-1][0]>0.02: o.append(q)
    return o
def lerp(a,b,k): return [x+(y-x)*k for x,y in zip(a,b)]
def at(v,t):
    for a,b in zip(v,v[1:]):
        if a[0]<=t<=b[0]: return lerp(a[1:],b[1:],(t-a[0])/(b[0]-a[0]))
def resample(p,step,closed=True):
    q=p+[p[0]] if closed else p
    s=[0]
    for a,b in zip(q,q[1:]): s.append(s[-1]+math.dist(a[:2],b[:2]))
    n=max(8,round(s[-1]/step)); o=[]; j=0
    for i in range(n if closed else n+1):
        t=s[-1]*i/n
        while j<len(s)-2 and s[j+1]<t: j+=1
        o.append(lerp(q[j],q[j+1],(t-s[j])/max(1e-9,s[j+1]-s[j])))
    return o,s[-1]
class Near:
    def __init__(self,p,c=40):
        self.p=p; self.c=c; self.g={}
        for i,q in enumerate(p): self.g.setdefault((int(q[0]//c),int(q[1]//c)),[]).append(i)
    def __call__(self,x,y):
        a,b=int(x//self.c),int(y//self.c); best=None
        for r in (1,3,8):
            for i in range(a-r,a+r+1):
                for j in range(b-r,b+r+1):
                    for k in self.g.get((i,j),()):
                        d=(self.p[k][0]-x)**2+(self.p[k][1]-y)**2
                        if best is None or d<best[0]: best=(d,k)
            if best: break
        if not best: return None
        n=len(self.p); k=best[1]; out=None
        for m in (k-1,k):
            A,B=self.p[m%n],self.p[(m+1)%n]; dx,dy=B[0]-A[0],B[1]-A[1]; L=math.hypot(dx,dy)
            t=min(1,max(0,((x-A[0])*dx+(y-A[1])*dy)/(L*L))); u,v=A[0]+dx*t,A[1]+dy*t; d=math.hypot(x-u,y-v)
            if out is None or d<out[0]: out=(d,m%n+t,((x-A[0])*-dy+(y-A[1])*dx)/L)
        return out
def fit(pts,base,step,wx,wz):
    n=len(base); near=Near(base); by=[[] for _ in range(n)]
    for x,y,z in pts:
        r=near(x,y)
        if r and r[0]<14: by[int(r[1])%n].append((r[1],r[2],z))
    out=[]
    for i in range(n):
        res=[]
        for which,w in ((1,wx),(2,wz)):
            h=w/step
            while True:
                S=[0]*5; k0=int(h)+1
                for k in range(-k0,k0+1):
                    for e in by[(i+k)%n]:
                        u=(e[0]-i+n/2)%n-n/2; a=abs(u)/h
                        if a>=1: continue
                        g=(1-a**3)**3; v=e[which]
                        S[0]+=g;S[1]+=g*u;S[2]+=g*u*u;S[3]+=g*v;S[4]+=g*u*v
                det=S[0]*S[2]-S[1]**2
                if S[0]>1.2 and det>1e-6: res.append((S[2]*S[3]-S[1]*S[4])/det); break
                h*=1.5
                if h>n: res.append(0); break
        A,B=base[i-1],base[(i+1)%n]; L=math.hypot(B[0]-A[0],B[1]-A[1]); nx,ny=-(B[1]-A[1])/L,(B[0]-A[0])/L
        out.append([base[i][0]+nx*res[0],base[i][1]+ny*res[0],res[1]])
    return out
out=[]; only=int(sys.argv[2]) if len(sys.argv)>2 else None
for c,gid in IDS.items():
    if only and c!=only: continue
    m=os.path.join(D,f'{c}-meta.json')
    if not os.path.exists(m): continue
    m=json.load(open(m)); laps=[]
    for i,l in enumerate(m['laps']):
        v=load(f'{c}-lap{i}.json'); a=P(l['date_start']); b=a+l['lap_duration']
        if len(v)<100: continue
        s=at(v,a); laps.append(([list(q[1:]) for q in v if a<=q[0]<=b],s,[list(q[1:]) for q in v]))
    if not laps: print(c,gid,'NO DATA'); continue
    base,L=resample(laps[0][0],4); pts=[q for l in laps for q in l[2]]
    for w in (26,20,16):
        base=fit(pts,base,4,w,70); base,L=resample(base,4)
    near=Near(base); r=[near(q[0],q[1]) for q in pts]; e=sorted(q[0] for q in r if q)
    starts=[near(*l[1][:2])[1] for l in laps if l[1]]; n=len(base)
    ref=starts[0]; st=ref+sum(((s-ref+n/2)%n-n/2) for s in starts)/len(starts); k=int(st)%n
    base=base[k:]+base[:k]; near=Near(base)
    pit=[]; q=load(f'{c}-pit.json')
    if q:
        f=[(near(x,y),x,y,z) for _,x,y,z in q]; far=[i for i,g in enumerate(f) if g[0] and g[0][0]>7]
        # the longest run off the racing line is the pit lane
        runs=[]; 
        for i in far:
            if runs and i-runs[-1][1]<=3: runs[-1][1]=i
            else: runs.append([i,i])
        if runs:
            a,b=max(runs,key=lambda g:sum(math.dist(f[i][1:3],f[i+1][1:3]) for i in range(g[0],g[1])))
            seg=[list(g[1:]) for g in f[max(0,a-3):b+4]]; o=[seg[0]]
            for g in seg[1:]:
                if math.dist(g[:2],o[-1][:2])>4: o.append(g)
            if len(o)>6:
                pit,_=resample(o,8,False)
                for _ in range(3): pit=[pit[0]]+[[ (A[j]+2*B[j]+C[j])/4 for j in range(3)] for A,B,C in zip(pit,pit[1:],pit[2:])]+[pit[-1]]
    line,L=resample(base,8); z=[p[2] for p in line]
    print(f"{c:4} {gid} {m['session']['circuit_short_name']:16} len {L:6.0f} pts {len(line)} fit p50 {e[len(e)//2]:.1f} p95 {e[int(len(e)*.95)]:.1f} m, climb {max(z)-min(z):5.1f}, starts spread {4*max(abs((s-st+n/2)%n-n/2) for s in starts):4.1f} m, pit {len(pit)}",flush=True)
    out.append({'id':gid,'key':c,'line':[round(v*10) for p in line for v in p],'pit':[round(v*10) for p in pit for v in p]})
json.dump({'tracks':out},open(sys.argv[1],'w'),separators=(',',':')); print(len(out),os.path.getsize(sys.argv[1]))
