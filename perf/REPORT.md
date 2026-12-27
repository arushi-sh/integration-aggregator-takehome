# Performance report

Generated: 2026-12-27 06:27 UTC

Load duration per concurrency level: `20s`.

| Concurrent virtual users | p50 end-to-end latency | p95 end-to-end latency | Throughput | Successful flows |
|---:|---:|---:|---:|---:|
| 1 | not measured | not measured | not measured | not measured |
| 5 | not measured | not measured | not measured | not measured |
| 10 | not measured | not measured | not measured | not measured |

No k6 summaries were available in this run, so no latency or throughput values are claimed. Run `make integration-test` followed by `make perf-test` against a working Minikube cluster.

The script requests a token asynchronously, polls its request ID, and records latency only after a completed response contains an access token. OAuth tokens are never written to this report.
