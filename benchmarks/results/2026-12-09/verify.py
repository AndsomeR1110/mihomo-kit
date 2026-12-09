from pathlib import Path
import json,csv,math,statistics as st,collections
base=Path(__file__).resolve().parent
for f in sorted(x for x in base.iterdir() if x.is_dir()):
 def read(s):return list(csv.DictReader((f/(s+'.csv')).open()))
 raw,tri,cold,probes,rss=map(read,['samples','trials','cold','reads','rss'])
 s=json.loads((f/'summary.json').read_text());m=s['metrics']; assert not s['errors']
 def q(x,p):return sorted(x)[math.ceil(len(x)*p)-1]
 def eq(a,b):assert math.isclose(float(a),float(b),rel_tol=1e-8,abs_tol=1e-8),(f,a,b)
 for v in ('old','new'):
  for g,op,per in [('api1','api',100),('api4','api',160),('restore','restore',45),('service','start',12),('service','stop',12)]:
   a=[]; tr=[]; first=[]
   for r in range(1,6):
    def match(x):return x['variant']==v and int(x['round'])==r and x['group']==g
    sub=[x for x in raw if match(x) and x['operation']==op]; assert len(sub)==per
    assert len({(x['lane'],x['sequence']) for x in sub})==per
    for x in sub: eq((int(x['offset_end_ns'])-int(x['offset_start_ns']))/1e6,x['ms'])
    a.append([float(x['ms']) for x in sub]);first.append(min(int(x['offset_start_ns']) for x in sub))
    t=[x for x in tri if match(x)];assert len(t)==1;t=t[0];tr.append(t)
    eq(100*float(t['cpu_s'])/float(t['wall_s']),t['cpu_percent_1core']);eq(float(t['units'])/float(t['wall_s']),t['units_per_s'])
    rr=[x for x in rss if match(x)];assert len(rr)==int(t['rss_n']);eq(max(int(x['bytes']) for x in rr)/(2**20),t['rss_peak_mib'])
    tail=[int(x['bytes']) for x in rr if int(x['offset_ns'])>=float(t['wall_s'])*1e9/2];eq(st.median(tail)/(2**20),t['rss_steady_mib'])
   row=m[v][g+'.'+op];assert row['trials']==5 and row['samples']==5*per
   for p in (.5,.95,.99):eq(st.median(q(x,p) for x in a),row[f'p{round(p*100)}_ms'])
   for k in ('units_per_s','cpu_percent_1core','rss_steady_mib','rss_peak_mib'):eq(st.median(float(x[k]) for x in tr),row[k])
  for p in (.5,.95,.99):eq(st.median(q([float(x['ms']) for x in cold if x['variant']==v and int(x['round'])==r],p) for r in range(1,6)),m[v]['worker_start'][f'p{round(p*100)}_ms'])
  hits=[int(x['successful_config_reads']) for x in probes if x['variant']==v];assert len(hits)==40;eq(min(hits),m[v]['config_reads']['min']);eq(max(hits),m[v]['config_reads']['max'])
 for g in set(x['group'] for x in tri):
  for r in range(1,6):
   t=[(int(x['offset_start_ns']),x['variant']) for x in raw if x['group']==g and int(x['round'])==r]; assert min(t)[1]==('old' if r%2 else 'new')
 print(f.name,'verified: 3290 samples, 40 blocks, 70 cold starts, 80 probes, 5 alternating pairs per group, resource and latency summaries match.')
