"""Same-runner, fixed-input control-plane benchmark. No real kit installation or egress."""
import base64, concurrent.futures, contextlib, csv, datetime as dt, gzip, hashlib, http.server
import json, math, os, pathlib, platform, plistlib, shutil, statistics as st, subprocess as sp
import sys, tempfile, threading, time, traceback
import psutil

P = pathlib.Path
HERE = P(__file__).resolve().parent
WIN = platform.system() == "Windows"
MAC = platform.system() == "Darwin"
PINS = ["9b1e78614ded347403261b4c2f13026dfa1fce2f", "4b7af6ec14bc75c23e7ecdeaec37f386b7f4e6e8"]
ROUNDS = 5
OPS = {"api1": (1,100), "api4": (4,40), "restore": (1,45), "service": (1,12)}
FILES = {"config.yaml":65536, "private/nodes.yaml":262144, "private/infra-direct.yaml":131072}
COLD, RAW, TRIAL, RSS, CHECKS, ERRORS = [], [], [], [], [], []
MONO = time.perf_counter_ns
ms = lambda a,b:(b-a)/1e6
def q(x,p):
    return sorted(x)[max(0,math.ceil(len(x)*p)-1)]
def jsonfile(path,v):
    path.write_text(json.dumps(v, ensure_ascii=False, indent=1),encoding="utf-8")
def csvfile(path,rows):
    if not rows: return
    with path.open("w",newline="", encoding="utf-8") as f:
        w=csv.DictWriter(f,fieldnames=list(rows[0])); w.writeheader(); w.writerows(rows)
def env_info():
    cpu = platform.processor()
    if MAC:
        cpu = sp.check_output(["sysctl","-n","machdep.cpu.brand_string"],text=True).strip()
    return dict(platform=platform.platform(),os=platform.system(),arch=platform.machine(),cpu_model=cpu,
                cpu_logical=psutil.cpu_count(),ram_bytes=psutil.virtual_memory().total,
                python=platform.python_version(),psutil=psutil.__version__,os_image=os.getenv("ImageOS"),
                os_image_version=os.getenv("ImageVersion"),ci_run=os.getenv("GITHUB_RUN_ID"),
                runner_label=os.getenv("RUNNER_OS"),harness=os.getenv("GITHUB_SHA"),
                utc=dt.datetime.now(dt.timezone.utc).isoformat(),pins=PINS,files_bytes=FILES,rounds=ROUNDS,
                data="fixed generated fixture; no real config, network core or production data", workloads=OPS,
                shell=(sp.check_output(["powershell.exe","-NoLogo","-NoProfile","-Command","$PSVersionTable.PSVersion.ToString()"],text=True).strip()
                       if WIN else sp.check_output(["/bin/bash","--version"],text=True).splitlines()[0]))
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_GET(self):
        if self.path!="/version":
            self.send_error(404); return
        body=b'{"version":"bench"}'
        self.send_response(200); self.send_header("Content-Length",str(len(body))); self.end_headers(); self.wfile.write(body)

def make_fixture(f,port):
    exp={}
    for name,n in FILES.items():
        head=(f"external-controller: 127.0.0.1:{port}\nsecret: ''\n" if name=="config.yaml" else "fixture: null\n").encode()
        padding=(b"# bench fixture padding.\n"*((n//25)+10))[:n-len(head)-1]
        data=head+padding+b"\n"
        assert len(data)==n
        exp[name]=hashlib.sha256(data).hexdigest()
        for base in ("live","backup/last-good"):
            dst=f/base/name; dst.parent.mkdir(exist_ok=True,parents=True); dst.write_bytes(data)
    return exp
def dirty(f):
    for name in FILES:
        with (f/"live"/name).open("r+b") as h: h.write(b"!")
def verify(f,expected):
    for name,d in expected.items():
        if hashlib.sha256((f/"live"/name).read_bytes()).hexdigest()!=d:
            raise RuntimeError("restored bytes differ: "+name)
def checked(args,**kwargs):
    return sp.run(args, check=True, stdout=sp.PIPE, stderr=sp.STDOUT, text=True,**kwargs)
@contextlib.contextmanager
def dummy_service(label,f):
    # Only disposable CI runner lifecycle. Never load the project service/driver.
    if os.getenv("GITHUB_ACTIONS")!="true" or os.getenv("RUNNER_ENVIRONMENT","github-hosted")!="github-hosted":
        yield None, "guard: hosted disposable runner required for native service"; return
    if WIN:
        parent=P(os.environ["ProgramFiles"])/label
        exe=parent/"inert.exe"; sc=str(P(os.environ["SystemRoot"])/"System32"/"sc.exe")
        owned=False; created=False; reason=None
        try:
            parent.mkdir(exist_ok=False); owned=True
            csc=P(os.environ["WINDIR"])/"Microsoft.NET/Framework64/v4.0.30319/csc.exe"
            checked([str(csc),"/nologo","/target:exe","/reference:System.ServiceProcess.dll",
                     "/out:"+str(exe),str(HERE/"Dummy.cs")])
            checked([sc,"create",label,"binPath=",f'"{exe}" {label}',"start=","demand",
                     "obj=","NT AUTHORITY\\LocalService"]); created=True
        except Exception as e:
            reason=str(e)+" "+getattr(e,"stdout","").__str__()[:300]
        try: yield "SCM" if created else None, reason
        finally:
            if created:
                sp.run([sc,"stop",label],stdout=sp.DEVNULL,stderr=sp.DEVNULL)
                sp.run([sc,"delete",label],stdout=sp.DEVNULL,stderr=sp.DEVNULL)
            if owned: shutil.rmtree(parent, ignore_errors=True)
    else:
        # Only a synthetic process in the unprivileged, isolated runner user's domain.
        dom=next((d for d in (f"gui/{os.getuid()}",f"user/{os.getuid()}") if
                  sp.run(["/bin/launchctl","print",d],stdout=sp.DEVNULL,stderr=sp.DEVNULL).returncode==0),None)
        (f/"dummy.plist").write_bytes(plistlib.dumps(dict(Label=label, RunAtLoad=True, ProgramArguments=["/bin/sleep","300"])))
        try: yield dom, (None if dom else "No usable native per-user launchd domain")
        finally:
            if dom: sp.run(["/bin/launchctl","bootout",dom+"/"+label],stdout=sp.DEVNULL,stderr=sp.DEVNULL)

class Worker:
    def __init__(self,root,f,label,domain):
        arg=(["powershell.exe","-NoProfile","-NoLogo","-NonInteractive","-ExecutionPolicy","Bypass","-File",
              str(HERE/"worker.ps1"),str(root),str(f),label] if WIN else
             ["/bin/bash",str(HERE/"worker.sh"),str(root),str(f),label,str(domain)])
        t=MONO(); self.p=sp.Popen(arg, stdin=sp.PIPE, stdout=sp.PIPE, text=True,encoding="utf-8",errors="replace",
                                   bufsize=1,env={**os.environ,"LC_ALL":"C"})
        if self.p.stdout.readline().strip()!="READY": raise RuntimeError("native worker startup failed")
        self.cold=ms(t,MONO()); self.ps=psutil.Process(self.p.pid)
    def command(self,cmd):
        self.p.stdin.write(cmd+"\n"); self.p.stdin.flush()
        r=self.p.stdout.readline().strip()
        if not r or r.startswith("ERR"): raise RuntimeError(cmd+": "+r)
        return r
    def cpu(self):
        vals=self.command("cpu").split()
        if vals[0]!="CPU": raise RuntimeError("bad CPU telemetry "+str(vals))
        if WIN: return float(vals[1])
        return sum(float(x.split("m")[0])*60+float(x.split("m")[1].rstrip("s")) for x in vals[1:])
    def close(self):
        try: self.p.stdin.close(); self.p.wait(timeout=5)
        except Exception: self.p.kill(); self.p.wait()
        self.p.stdout.close()

def run_group(r,variant,root,f,label,dom,kind,expected):
    lanes,n=OPS[kind]; ws=[]; srows=[]; points=[]; checks=[]
    def work(w,lane):
        data=[]
        for seq in range(n):
            for cmd in (["start","stop"] if kind=="service" else ["restore" if kind=="restore" else "api"]):
                if cmd=="restore": dirty(f)
                start=MONO(); ans=w.command(cmd); end=MONO()
                if ans!="OK": raise RuntimeError("unexpected "+cmd+": "+ans)
                if cmd=="restore": verify(f,expected)
                data.append(dict(round=r,variant=variant,group=kind,lane=lane,sequence=seq,
                                 operation=cmd,offset_start_ns=start,offset_end_ns=end,ms=ms(start,end)))
        return data
    def sample():
        seen=set(); total=0
        for w in ws:
            try: pp=[w.ps,*w.ps.children(recursive=True)]
            except psutil.Error: pp=[w.ps]
            for p in pp:
                if p.pid in seen: continue
                try: total+=p.memory_info().rss; seen.add(p.pid)
                except psutil.Error: continue
        points.append((MONO(),total))
    def monitoring():
        while not stop.wait(.030): sample()
    try:
        for i in range(lanes):
            w=Worker(root,f,label,dom); ws.append(w)
            COLD.append(dict(round=r,variant=variant,group=kind,lane=i,ms=w.cold))
        if kind=="api1":
            for i in range(8):
                msg=ws[0].command("probe").split()
                if len(msg)!=2 or msg[0]!="COUNT": raise RuntimeError("invalid probe "+str(msg))
                checks.append(dict(round=r,variant=variant,request=i,successful_config_reads=int(msg[1])))
        for w in ws:
            for _ in range(1 if kind=="service" else 4):
                for cmd in (["start","stop"] if kind=="service" else ["restore" if kind=="restore" else "api"]):
                    if cmd=="restore": dirty(f)
                    if w.command(cmd)!="OK": raise RuntimeError("warmup")
                    if cmd=="restore": verify(f,expected)
        cpu0=sum(w.cpu() for w in ws); stop=threading.Event()
        sample(); monitor=threading.Thread(target=monitoring); monitor.start()
        try:
            t0=MONO()
            with concurrent.futures.ThreadPoolExecutor(lanes) as pool:
                futures=[pool.submit(work,w,i) for i,w in enumerate(ws)]
                for x in futures: srows.extend(x.result())
            t1=MONO()
        finally: stop.set(); monitor.join()
        sample(); cpu1=sum(w.cpu() for w in ws)
        sec=(t1-t0)/1e9; mid=(t0+t1)/2
        d=dict(round=r,variant=variant,group=kind,wall_s=sec,cpu_s=cpu1-cpu0,
               cpu_percent_1core=(cpu1-cpu0)*100/sec,rss_peak_mib=max(p[1] for p in points)/2**20,
               rss_steady_mib=st.median([p[1] for p in points if p[0]>=mid] or [points[-1][1]])/2**20,
               rss_n=len(points),units=n*lanes,units_per_s=n*lanes/sec)
        # Validation is excluded from operation latency, included in measured block throughput.
        RAW.extend(srows); TRIAL.append(d); CHECKS.extend(checks)
        for t,rss in points: RSS.append(dict(round=r,variant=variant,group=kind,offset_ns=t-t0,bytes=rss))
        print(f"completed round={r} variant={variant} group={kind} successes={len(srows)}",flush=True)
    finally:
        for w in ws: w.close()
def summarize(env):
    metrics={}
    for variant in ("old","new"):
        rows={}
        rr=[x for x in TRIAL if x["variant"]==variant]
        raw=[x for x in RAW if x["variant"]==variant]
        for group in OPS:
            blocks=[x for x in rr if x["group"]==group]
            if not blocks: continue
            ops=sorted(set(x["operation"] for x in raw if x["group"]==group))
            for op in ops:
                a=[[x["ms"] for x in raw if x["round"]==b["round"] and x["group"]==group and x["operation"]==op] for b in blocks]
                row={f"p{round(p*100)}_ms":st.median(q(y,p) for y in a) for p in (.5,.95,.99)}
                row.update({k:st.median(b[k] for b in blocks) for k in
                            ("units_per_s","cpu_percent_1core","rss_steady_mib","rss_peak_mib")})
                row.update(trials=len(blocks),samples=sum(map(len,a)))
                rows[group+"."+op]=row
        c=[[x["ms"] for x in COLD if x["variant"]==variant and x["round"]==i] for i in range(1,ROUNDS+1)]
        c=[x for x in c if x]
        if c: rows["worker_start"]={f"p{round(p*100)}_ms":st.median(q(y,p) for y in c) for p in (.5,.95,.99)}|{"samples":sum(map(len,c)),"trials":len(c)}
        v=[x["successful_config_reads"] for x in CHECKS if x["variant"]==variant]
        if v: rows["config_reads"]={"min":min(v),"max":max(v),"median":st.median(v),"requests":len(v)}
        metrics[variant]=rows
    return {"environment":env,"metrics":metrics,"errors":ERRORS}
def main():
    if not WIN and not MAC: raise SystemExit("Native Windows or macOS required")
    before,after,out=map(lambda x:P(x).resolve(),sys.argv[1:4]); out.mkdir(exist_ok=True,parents=True)
    for root,pin in zip((before,after),PINS):
        if checked(["git","-C",str(root),"rev-parse","HEAD"]).stdout.strip()!=pin: raise RuntimeError("source SHA mismatch")
    env=env_info()
    with tempfile.TemporaryDirectory() as path, http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler) as server:
        fixture=P(path); port=server.server_address[1]; expected=make_fixture(fixture,port)
        env["fixture_sha256"]=expected; env["http_fixture"]="loopback; 19 byte JSON; ephemeral port shared by both variants"
        th=threading.Thread(target=server.serve_forever,daemon=True); th.start()
        label="DotBench"+str(os.getpid())
        with dummy_service(label,fixture) as (dom,reason):
            env["dummy_service_domain"]=dom; env["service_setup_error"]=reason
            for r in range(1,ROUNDS+1):
                variants=[("old",before),("new",after)]
                if r%2==0: variants.reverse()
                for kind in OPS:
                    for v,root in variants:
                        if kind=="service" and not dom: continue
                        try: run_group(r,v,root,fixture,label,dom,kind,expected)
                        except Exception as e:
                            ERRORS.append(dict(round=r,variant=v,group=kind,reason=str(e))); traceback.print_exc()
                            if kind=="service":
                                if WIN: sp.run(["sc.exe","stop",label],stdout=sp.DEVNULL,stderr=sp.DEVNULL)
                                else: sp.run(["/bin/launchctl","bootout",dom+"/"+label],stdout=sp.DEVNULL,stderr=sp.DEVNULL)
            server.shutdown()
    summary=summarize(env)
    for name,rows in [("samples",RAW),("trials",TRIAL),("cold",COLD),("rss",RSS),("reads",CHECKS)]: csvfile(out/(name+".csv"),rows)
    jsonfile(out/"summary.json",summary)
    # Structured summary in job logs; complete raw data available as the run's artifact.
    print("BENCH_SUMMARY_BASE64 "+base64.b64encode(json.dumps(summary,separators=(",",":")).encode()).decode(),flush=True)
    for fn in sorted(out.glob("*")):
        blob=fn.read_bytes(); print("BENCH_FILE",fn.name,len(blob),hashlib.sha256(blob).hexdigest())
    print("logical operation-time/transport only; service throughput=whole start+stop pairs/s")
    if ERRORS or not env["dummy_service_domain"]: sys.exit(2)
if __name__=="__main__": main()
