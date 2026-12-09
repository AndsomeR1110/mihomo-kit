"""Native loopback /version-only allocation ablation. Disposable isolated copies; no SCM or application core."""
import csv,hashlib,json,os,pathlib,shutil,subprocess,sys,tempfile,threading
P=pathlib.Path
here=P(__file__).resolve();root=here.parents[2];sys.path.insert(0,str(root/'benchmarks/native-paired'))
# This file is named run.py; import the pinned driver under a distinct module name.
import importlib.util
spec=importlib.util.spec_from_file_location('baseline_harness',root/'benchmarks/native-paired/run.py')
b=importlib.util.module_from_spec(spec);spec.loader.exec_module(b)
if not b.WIN:raise SystemExit('requires native Windows')
out=P(sys.argv[1]).resolve();out.mkdir(parents=True,exist_ok=True)
with tempfile.TemporaryDirectory() as d,b.http.server.ThreadingHTTPServer(('127.0.0.1',0),b.Handler) as http:
 f=P(d);exp=b.make_fixture(f,http.server_address[1]);threading.Thread(target=http.serve_forever,daemon=True).start()
 codes={};prod='404fdb00c94eb71cb7272487d75dd3e7a206f992'
 for tag in ['current','small-config','small-body','both']:
    dst=f/tag;dst.mkdir();(dst/'scripts').mkdir()
    for name in ['common.ps1','service-state.ps1']:
        p=root/'scripts'/name; data=p.read_bytes()
        if name=='common.ps1':
            if tag in ('small-config','both'):
                assert data.count(b'[char[]]::new(2048)')==1;data=data.replace(b'[char[]]::new(2048)',b'[char[]]::new(256)')
            if tag in ('small-body','both'):
                old=b'$reader = [IO.StreamReader]::new($Stream, [Text.Encoding]::UTF8, $false, 4096, $true)'
                assert data.count(old)==1;data=data.replace(old,old.replace(b'4096',b'128'))
        (dst/'scripts'/name).write_bytes(data)
    codes[tag]=dst
 names=list(codes);orders=[names,names[2:]+names[:2],names[::-1],names[1:]+names[:1],names[3:]+names[:3]]
 for r,order in enumerate(orders,1):
    for g in ('api1','api4'):
        for tag in order:b.run_group(r,tag,codes[tag],f,'DotBench'+str(os.getpid()),None,g,exp)
 http.shutdown()
env=b.env_info();env.update(source=prod,fixture_sha256=exp,arm_order=orders)
b.jsonfile(out/'environment.json',env)
for name,rows in [('samples',b.RAW),('trials',b.TRIAL),('rss',b.RSS),('cold',b.COLD),('reads',b.CHECKS)]:b.csvfile(out/(name+'.csv'),rows)
