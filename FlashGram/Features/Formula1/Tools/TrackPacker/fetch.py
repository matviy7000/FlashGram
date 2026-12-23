# RUN: python3 -I fetch.py  - one race per circuit: laps, pits, four quick laps' positions, one trip through the pits
import json,os,sys,time,urllib.request,urllib.error,gzip,collections
from datetime import datetime,timedelta
O=os.path.join(os.path.dirname(os.path.abspath(__file__)),'raw')
def get(path,name):
    f=os.path.join(O,name)
    if os.path.exists(f): return json.load(open(f))
    for attempt in range(6):
        time.sleep(2.1)
        try:
            r=urllib.request.Request('https://api.openf1.org/v1/'+path,headers={'Accept-Encoding':'gzip','User-Agent':'track-packer/1.0'})
            with urllib.request.urlopen(r,timeout=40) as h:
                b=h.read(); b=gzip.decompress(b) if h.headers.get('Content-Encoding')=='gzip' else b
            d=json.loads(b); json.dump(d,open(f,'w')); return d
        except urllib.error.HTTPError as e:
            print(' ',name,e.code,flush=True)
            if e.code==404: return []
            time.sleep(12)
        except Exception as e: print(' ',name,e,flush=True); time.sleep(5)
    return []
P=lambda s: datetime.fromisoformat(s)
E=lambda d: d.strftime('%Y-%m-%dT%H:%M:%S.%f')[:-3]
done=set()
for y in (2026,2025):
    ss=get(f'sessions?year={y}&session_name=Race',f'sessions{y}.json')
    for s in ss:
        c=s['circuit_key']; k=s['session_key']
        if c in done or s.get('is_cancelled') or P(s['date_end']).timestamp()>time.time(): continue
        laps=[l for l in get(f'laps?session_key={k}',f'{c}-laps.json') if l.get('lap_duration') and l.get('date_start') and not l.get('is_pit_out_lap') and l['lap_number']>1]
        if not laps: print('no laps',s['circuit_short_name'],flush=True); continue
        best={}
        for l in laps:
            n=l['driver_number']
            if n not in best or l['lap_duration']<best[n]['lap_duration']: best[n]=l
        for i,l in enumerate(sorted(best.values(),key=lambda l:l['lap_duration'])[:4]):
            a=P(l['date_start'])-timedelta(seconds=1.5); b=P(l['date_start'])+timedelta(seconds=l['lap_duration']+1.5)
            get(f"location?session_key={k}&driver_number={l['driver_number']}&date%3E{E(a)}&date%3C{E(b)}",f'{c}-lap{i}.json')
        json.dump({'session':s,'laps':sorted(best.values(),key=lambda l:l['lap_duration'])[:4]},open(f'{O}/{c}-meta.json','w'))
        pits=[p for p in get(f'pit?session_key={k}',f'{c}-pits.json') if p.get('lane_duration') or p.get('pit_duration')]
        pits=sorted([p for p in pits if 12<(p.get('lane_duration') or p['pit_duration'])<45],key=lambda p:(p.get('lane_duration') or p['pit_duration']))
        if pits:
            p=pits[len(pits)//3]; d=p.get('lane_duration') or p['pit_duration']; t=P(p['date'])
            get(f"location?session_key={k}&driver_number={p['driver_number']}&date%3E{E(t-timedelta(seconds=d+14))}&date%3C{E(t+timedelta(seconds=d+14))}",f'{c}-pit.json')
        done.add(c); print(y,c,s['circuit_short_name'],len(laps),flush=True)
print('DONE',len(done))
