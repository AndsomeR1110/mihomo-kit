# Raw, native, synthetic fixtures

All ZIPs are the original, byte-for-byte GitHub Actions artifact downloads. Verify
with `sha256sum -c SHA256SUMS`. The archives contain only numeric CSVs/JSON
and labels for synthetic fields. No installed core, account credential or
production database is required. For an A/B/C run, extract each OS to a
separate empty directory, then run:

```
python benchmarks/diagnosis/summarize.py /path/to/extracted-output
```

- `reproduction-*`: uninstrumented main/pre pairs, 5 rounds. The Windows
  job's subsequent attribution step was incomplete; discard its partial
  profile CSVs and use `attribution-windows.zip`.
- `attribution-*`: clean, separate instrumentation on the pre-fix code
  with field-open tracing, real CLR counters and transaction-path ablation.
- `candidate-a-*`: main/pre/first bounded-reader candidate. The HTTP
  candidate failed end-to-end tail acceptance and was **not** retained.
- `buffers-windows.zip`: separate Windows-only four-arm, /version-only
  allocation ablation. Re-run from e86db72ce82bbbb2d75a9c3da847a1eb39fa2b29
  with the workflow of that revision. No service, external network or
  production input.
- `acceptance-*`: final main/pre/branch-head product code. The Windows HTTP
  path is byte-identical to pre; only snapshot native path composition is
  active. The macOS pure parser is independently measured, not wired into
  the actual HTTP endpoint. See RESULTS.zh-CN.md for within-run comparisons.

Use the linked run or pinned test revision when replaying a historical
candidate. Do not subtract metrics from distinct VMs as a causal result.
