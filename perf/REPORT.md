# Performance report

Generated locally: 2026-12-27

Load duration per concurrency level: `20s` using Grafana k6 `1.4.2` against
the running Minikube service and OpenBao plugin. The k6 runner ran inside the
cluster so requests used the application Service address.

| Concurrent virtual users | p50 end-to-end latency | p95 end-to-end latency | Successful flows/s | Successful flows |
|---:|---:|---:|---:|---:|
| 1 | 103 ms | 105 ms | 9.70 | 100% (195/195) |
| 5 | 103 ms | 105 ms | 48.61 | 100% (975/975) |
| 10 | 103 ms | 106 ms | 96.52 | 100% (1940/1940) |

Each concurrency level was measured once. Latency covers the full asynchronous
request and polling flow and is recorded only for completed responses that
contain an access token. Tokens are not included in this report.
