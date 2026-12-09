"""Recompute paired latency/resources and check row counts/timings without third party packages."""
from pathlib import Path
from collections import defaultdict,Counter
import csv,math,statistics as st,sys,json
def read(p):
    with p.open(encoding='utf-8-sig',newline='') as f:return list(csv.DictReader(f))
def pct(xs,p):return sorted(xs)[max(0,math.ceil(len(xs)*p)-1)]
def medpct(blocks,p):return st.median(pct(x,p) for x in blocks)
def same(a,b):
    assert math.isclose(float(a),float(b),rel_tol=1.e-7,abs_tol=1.e-6),(a,b)
jobs=[('api1','api',100),('api4','api',160),('restore','restore',45),('service','start',12),('service','stop',12)]
def summarize(d):
    raw=read(d/'samples.csv');trials=read(d/'trials.csv');rss=read(d/'rss.csv');cold=read(d/'cold.csv');reads=read(d/'reads.csv')
    result={}
    for v in sorted(set(r['variant'] for r in raw)):
        per={}
        for g,op,n in jobs:
            blocks=[];ts=[]
            for rnd in range(1,6):
                key=lambda x:x['group']==g and x['variant']==v and int(x['round'])==rnd
                rows=[x for x in raw if key(x) and x['operation']==op]
                assert len(rows)==n and len({(x['lane'],x['sequence']) for x in rows})==n,(g,op,v,rnd)
                for x in rows:same((int(x['offset_end_ns'])-int(x['offset_start_ns']))/1e6,x['ms'])
                blocks.append([float(x['ms']) for x in rows]);block=[x for x in trials if key(x)];assert len(block)==1
                t=block[0];ts.append(t);points=[x for x in rss if key(x)];assert len(points)==int(t['rss_n'])
                same(float(t['units'])/float(t['wall_s']),t['units_per_s']);same(float(t['cpu_s'])*100/float(t['wall_s']),t['cpu_percent_1core'])
                same(max(int(x['bytes']) for x in points)/2**20,t['rss_peak_mib'])
                same(st.median(int(x['bytes']) for x in points if int(x['offset_ns'])>=float(t['wall_s'])*5e8)/2**20,t['rss_steady_mib'])
            row={f'p{int(p*100)}':medpct(blocks,p) for p in (.5,.95,.99)}
            row.update({k:st.median(float(x[k]) for x in ts) for k in ('units_per_s','cpu_percent_1core','rss_steady_mib','rss_peak_mib')})
            row.update(n=5*n,round_p50=[pct(x,.5) for x in blocks],round_p99=[pct(x,.99) for x in blocks]);per[g+'.'+op]=row
        starts=[[float(x['ms']) for x in cold if x['variant']==v and int(x['round'])==rnd] for rnd in range(1,6)]
        assert all(len(x)==7 for x in starts)
        per['cold']={str(int(p*100)):medpct(starts,p) for p in (.5,.95,.99)}
        hits=[int(x['successful_config_reads']) for x in reads if x['variant']==v];assert len(hits)==40
        per['reads']=dict(Counter(hits));result[v]=per
    return {'rows':len(raw),'blocks':len(trials),'cold_runs':len(cold),'counted_requests':len(reads),'metrics':result}
if __name__=='__main__':
    print(json.dumps(summarize(Path(sys.argv[1])),indent=2))
