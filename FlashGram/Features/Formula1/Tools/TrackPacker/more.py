# RUN: python3 -I more.py  - fill the gaps: Monaco, Hungaroring laps, Shanghai and Hungaroring pits
import json,os,importlib.util,time,math
from datetime import datetime,timedelta
H=os.path.dirname(os.path.abspath(__file__)); O=H+'/raw'
src=open(H+'/fetch.py').read().split('done=set()')[0]; exec(compile(src,'f','exec'))
def gaps(d):
    v=sorted((P(r['date']).timestamp(),r['x'],r['y']) for r in d if r.get('x') or r.get('y'))
    return max([math.dist(a[1:],b[1:])/10 for a,b in zip(v,v[1:])] or [9999]),len(v)
def laps(c,s,want=4,skip=0):
    k=s['session_key']; L=[l for l in get(f'laps?session_key={k}',f'{c}-{k}-laps.json') if l.get('lap_duration') and l.get('date_start') and not l.get('is_pit_out_lap') and l['lap_number']>1]
    L.sort(key=lambda l:l['lap_duration']); kept=[]; seen={}
    for l in L:
        if len(kept)==want: break
        if seen.get(l['driver_number'],0)>=2: continue
        seen[l['driver_number']]=seen.get(l['driver_number'],0)+1
        a=P(l['date_start'])-timedelta(seconds=1.5); b=P(l['date_start'])+timedelta(seconds=l['lap_duration']+1.5)
        d=get(f"location?session_key={k}&driver_number={l['driver_number']}&date%3E{E(a)}&date%3C{E(b)}",f"{c}-{k}-try{l['driver_number']}-{l['lap_number']}.json")
        g=gaps(d); print(' ',c,l['driver_number'],l['lap_number'],'gap %.0f n %d'%g,flush=True)
        if g[0]<110 and g[1]>150: json.dump(d,open(f'{O}/{c}-lap{len(kept)}.json','w')); kept.append(l)
        elif len(seen)>9 and not kept: return False
    if kept: json.dump({'session':s,'laps':kept},open(f'{O}/{c}-meta.json','w'))
    return len(kept)
def pit(c,s):
    k=s['session_key']; ps=sorted([p for p in get(f'pit?session_key={k}',f'{c}-{k}-pits.json') if 12<(p.get('lane_duration') or p.get('pit_duration') or 0)<45],key=lambda p:p.get('lane_duration') or p['pit_duration'])
    for p in ps[len(ps)//3:][:6]:
        d=p.get('lane_duration') or p['pit_duration']; t=P(p['date'])
        r=get(f"location?session_key={k}&driver_number={p['driver_number']}&date%3E{E(t-timedelta(seconds=d+14))}&date%3C{E(t+timedelta(seconds=d+14))}",f"{c}-{k}-pt{p['driver_number']}.json")
        g=gaps(r); print('  pit',c,p['driver_number'],'gap %.0f n %d'%g,flush=True)
        if g[1]>60 and g[0]<110: json.dump(r,open(f'{O}/{c}-pit.json','w')); return True
S={y:get(f'sessions?year={y}&session_name=Race',f'sessions{y}.json') for y in (2026,2025,2024)}
find=lambda c,y: next((s for s in S[y] if s['circuit_key']==c),None)
for c,years in ((22,(2025,2024)),(4,(2026,2025))):
    for y in years:
        s=find(c,y)
        if s and laps(c,s): pit(c,s); print(c,y,'ok',flush=True); break
pit(49,find(49,2026)) or (find(49,2025) and pit(49,find(49,2025)))
print('MORE DONE')
