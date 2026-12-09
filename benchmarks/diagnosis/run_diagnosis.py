"""Native, fixed synthetic input; never execute the actual core/driver or contact any external endpoint."""
import csv, hashlib, json, os, pathlib, shutil, subprocess as sp, sys, tempfile, threading
P=pathlib.Path
HERE=P(__file__).resolve().parent
sys.path.insert(0,str(HERE.parent/'native-paired'))
import run as b
BASE='9b1e78614ded347403261b4c2f13026dfa1fce2f'
PRE='ebbbb1cfab7f2b0c83f695c4ce84647e6c8b219c'
mode=sys.argv[1]
main,before,candidate,out=map(lambda x:P(x).resolve(),sys.argv[2:6])
out.mkdir(parents=True,exist_ok=True)
rev=lambda p:b.checked(['git','-C',str(p),'rev-parse','HEAD']).stdout.strip()
assert rev(main)==BASE and rev(before)==PRE
prod=['scripts/common.ps1','scripts/service-state.ps1','macos/scripts/common.sh']
variant=any((before/p).read_bytes()!=(candidate/p).read_bytes() for p in prod)
if not b.WIN and not b.MAC: raise SystemExit('native runners only')

def paired():
    # Same fixture, runner, process accounting, warmups, loads, recovery validations and estimator as the frozen harness.
    # Freeze main + pre; when a product patch exists, retain the exact same paired work and include fixed.
    codes={'main':main,'pre':before}
    if variant: codes['fixed']=candidate
    env=b.env_info(); env.update(pins={v:rev(p) for v,p in codes.items()},harness_sha256=hashlib.sha256((HERE.parent/'native-paired/run.py').read_bytes()).hexdigest())
    with tempfile.TemporaryDirectory() as d,b.http.server.ThreadingHTTPServer(('127.0.0.1',0),b.Handler) as http:
        f=P(d); exp=b.make_fixture(f,http.server_address[1]); env['fixture_sha256']=exp
        threading.Thread(target=http.serve_forever,daemon=True).start()
        label='DotBench'+str(os.getpid())
        with b.dummy_service(label,f) as (domain,reason):
            if not domain: raise RuntimeError(reason)
            env['dummy_service_domain']=domain
            for r in range(1,b.ROUNDS+1):
                arms=list(codes)
                if len(codes)==2:
                    if r%2==0: arms.reverse()
                else:
                    orders=[['main','pre','fixed'],['fixed','pre','main'],['pre','fixed','main'],['main','fixed','pre'],['fixed','main','pre']]
                    arms=orders[r-1]
                for kind in b.OPS:
                    for arm in arms: b.run_group(r,arm,codes[arm],f,label,domain,kind,exp)
        http.shutdown()
    for name,rows in [('samples',b.RAW),('trials',b.TRIAL),('cold',b.COLD),('rss',b.RSS),('reads',b.CHECKS)]: b.csvfile(out/(name+'.csv'),rows)
    b.jsonfile(out/'environment.json',env)

def probes():
    if not b.WIN:
        # Count actual reads and label the top-level fields, without recording configuration contents.
        with tempfile.TemporaryDirectory() as d, b.http.server.ThreadingHTTPServer(('127.0.0.1',0), b.Handler) as http:
            f=P(d); b.make_fixture(f,http.server_address[1]); threading.Thread(target=http.serve_forever,daemon=True).start()
            rows=[]
            for label,root in [('main',main),('pre',before),('candidate',candidate)]:
                for i in range(8):
                    res=b.checked(['/bin/bash',str(HERE/'read-trace.sh'),str(root),str(f)]).stdout.strip().splitlines()
                    rows.append(dict(arm=label,repetition=i,read_trace='|'.join(res)))
            b.csvfile(out/'read-trace.csv',rows); http.shutdown()
            helper=candidate/'macos/scripts/read-controller-settings.sh'
            if helper.exists():
                profile=[]
                for r in range(5):
                    arms=['two','one'] if r%2==0 else ['one','two']
                    for arm in arms:
                        proc=sp.Popen(['/bin/bash',str(HERE/'read-only-worker.sh'),str(before),str(helper),str(f),arm],
                                      stdin=sp.PIPE,stdout=sp.PIPE,text=True,bufsize=1)
                        assert proc.stdout.readline().strip()=='READY'
                        try:
                            for i in range(-4,100):
                                t=b.MONO();proc.stdin.write('read\n');proc.stdin.flush();ret=proc.stdout.readline().strip();e=b.MONO()
                                assert ret=='OK',ret
                                if i>=0: profile.append(dict(round=r+1,arm=arm,seq=i,ms=b.ms(t,e)))
                            proc.stdin.write('count\n');proc.stdin.flush();number=proc.stdout.readline().strip()
                            expected=2 if arm=='two' else 1
                            assert number==str(expected),(number,expected)
                            for row in profile[-100:]: row['separately_counted_opens']=int(number)
                        finally:
                            proc.stdin.close();proc.wait(timeout=10)
                b.csvfile(out/'parser-only.csv',profile)
        return
    with tempfile.TemporaryDirectory() as d, b.http.server.ThreadingHTTPServer(('127.0.0.1',0),b.Handler) as http:
        f=P(d); b.make_fixture(f,http.server_address[1]); threading.Thread(target=http.serve_forever,daemon=True).start()
        args=['powershell.exe','-NoLogo','-NonInteractive','-NoProfile','-ExecutionPolicy','Bypass','-File',str(HERE/'probe.ps1')]
        for label,root in [('main',main),('pre',before)]+([('fixed',candidate)] if variant else []):
            for i in range(5):
                sp.run(args+[str(root),str(f),str(out),label,str(i)],check=True)
        http.shutdown()
if mode=='paired': paired()
elif mode=='probes': probes()
else: raise ValueError(mode)
