# Native control-plane regression diagnosis (synthetic, not a production benchmark)

The branch-only `control-plane-diagnosis.yml` runs on fresh GitHub-hosted
`windows-2022` and `macos-15` VMs. On each VM check out main at
`9b1e78614ded347403261b4c2f13026dfa1fce2f`, the frozen pre-fix branch at
`ebbbb1cfab7f2b0c83f695c4ce84647e6c8b219c`, and the candidate being tested.
Python 3.12, psutil 6.1.1. No secrets, deployment, kernel, TUN, remote
controller, proxy traffic, or real service settings. Use only a disposable
GitHub-hosted VM for the synthetic SCM/launchd lifecycle.

```
python candidate/benchmarks/diagnosis/run_diagnosis.py paired main-anchor before candidate output
python candidate/benchmarks/diagnosis/run_diagnosis.py probes main-anchor before candidate output
python candidate/benchmarks/diagnosis/summarize.py output
```

## Phases and measurements

1. **Before changing product behavior**: run the original workload on main and
   the frozen refactor, five alternating rounds, within one machine per OS.
   Independent attribution experiments use other workers. These probe times
   must never be combined with uninstrumented latency samples.
2. Re-run the same workload with main, pre and candidate co-resident on the
   same runner and the same fixture per platform. The five posted orders
   spread the arms over the three positions (not a fully balanced six-round
   Latin square). Different workflow runs are not the same VM, CPU model,
   noise realization or ephemeral port. Compare arms **within** each run,
   not an absolute latency collected on a different machine.
3. Windows probes record QPC segments inside the API, CLR GC generation
   counters and process-specific JIT method counts (or -1 if unavailable) on
   top of 12 warmups; 140 samples per process, five independent processes.
   Total, configuration, HTTP setup, blocking GetResponse, body and JSON are
   measured; section medians need not sum to the median total. Separately
   counterbalance unchanged versus .NET path resolution in the real staged
   restore. Four warmups, 45 restores per arm per process. Hash verification
   is outside the stopwatch. Bench-only instrumentation never disables a
   lock, undo copy, directory/file check or atomic replace. On macOS, observe
   only the labels of actual grep/awk config reads on eight untimed synthetic
   API calls per arm; the timed operation has no command wrappers.
4. See the frozen [workload definition](../native-paired/README.md) for exact
   fixtures, metrics and limits. Every service call uses the harmless
   synthetic fixture; Windows is real SCM LocalService, macOS is per-user
   launchd. RSS is sampled (worker+observable children); CPU excludes the
   separate service, HTTP responder and benchmark parent. A lifecycle rate
   counts start+stop pairs, not two separate requests. No database/binary
   measurements apply. A SHA256 check follows every restore in all arms.
5. Offline regression checks cover same-generation configuration and literal
   argument boundaries, late/blank/duplicate keys, partial records and
   protected snapshot contracts. A clean CI job must run the PowerShell 5.1
   and 7 suites and macOS fixture contracts. No production-system conclusion
   or universal worst-case latency guarantee follows from this experiment.

**macOS boundary.** The product common.sh is unchanged; its full HTTP result still
measures the two-read code. The independent no-network read-controller-settings.sh
parser is evaluated separately in a five-round, counterbalanced, warm Bash
microbenchmark (100 paired-value parses per arm/round; four warmups, same 64 KiB
synthetic config). It opens a fresh file, never logs parsed data; field-argument
contracts compare both parsers. parser-only.csv reports elapsed IPC + parse,
not a deployed end-to-end improvement. A separate per-block open-count probe
is repeated in the CSV for grouping; it is not 100 independent open probes.
