# Run the Phase 2 benchmark

From the Jarvis task workspace, with the `qsql-topiclist` container already running, use the lease-backed scripts. Do not rebuild the fixture for a normal rerun.

```bash
bash stage-phase2.sh bench.rb phase2/adapter.rb phase2/access.rb phase2/auth_data.rb \
  phase2/topic_data.rb phase2/plugin_data.rb phase2/measure.rb phase2/redis_proof.rb phase2/run.rb
bash run-phase2.sh all
# Use the basename printed in the first [qsql-phase2] artifacts line:
bash collect-phase2.sh all-YYYYMMDD-PID-SUFFIX
python3 summarize-phase2.py artifacts/phase2/all-YYYYMMDD-PID-SUFFIX
bash phase2/verify-source.sh
```

The production environment is the retained Phase 1 `production.env`. The container clone is `plugins/discourse-qsql-bench/vendor/qsql` at the SHA in `QSQL_REV`; no patch is necessary. `run-phase2.sh` supports `smoke`, `parity`, `inventory`, `timed`, and `all`; use `all` for a reportable run because it gates timing on parity and SQL/Redis checks. The full run takes several minutes. In the unlikely event of a periodic Redis secret check landing in only one trace, the inventory shows that extra read and fails closed; preserve the failed trace and rerun under the same protocol rather than deleting the read. The same applies to unexpected SQL.

The output folders are private. SQL can contain token hashes from the existing authentication path; Redis reads record key argument fingerprints, never values or raw Redis keys. The byte diffs are expected to be empty; `checks.json` records each diff process's exit status and response SHA-256.
