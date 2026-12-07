# Jido Durable on PostgreSQL with 100 Actions

## Shipping decision

Use an append-only row per confirmed authored component, a complete recovery checkpoint every 25 completions, and a compact terminal receipt. Use 25 as the starting interval for these workloads. An execution stopped at Action 99 restores snapshot 75 and applies 24 changes. Store large immutable payloads once per execution. Publish the receipt before reclaiming either the journal or its payloads.

On the serial chain, increasing the interval from 10 to 25 reduced median start WAL from 473 to 291 KiB. Recovery from Action 99 took 21.8 and 22.0 ms at p95, respectively. With 16 KiB values the longer interval saved 205 KiB of start WAL and cost 3.2 ms at recovery p95. Append / 25 used the least start WAL on all four workloads.

Keep Runic responsible for execution. The first production integration should put the layout behind the existing direct Durable operation and replay contracts. Deploy readers for the old and new records before enabling new writers. A production candidate must also pass the existing ownership, deadline, failure, uncertain-outcome and wait tests. The checks here cover the tested Flow shapes with a single writer. General graph pruning and cluster-wide writer safety require separate proof before rollout.

## What the three spikes showed

1. **Paging the index works within the existing host.** The serial Flow wrote 1,744,905 bytes of index values in the current layout and 223,113 bytes in 32-entry pages. Both made 305 index updates. Median total start WAL fell from 3,731 to 2,017 KiB. The terminal result still took 509 reads. The 60th physical delete was interrupted, then cleanup was retried from stored state. Both variants removed every execution record. Paging addresses the index amplification and preserves the cost of the original terminal read path.
2. **The restorable graph grows even for a chain of integers.** The serial recovery state measured 35,087 bytes at Action 1, 159,773 at Action 50, and 284,568 at Action 99. The encoded state retained 102 pending edges at each of those points. Jido's compiled output collects effects from the components. In an independent graph reduction test, removing pending join contributions at Action 50 prevented the correct result for all four tested shapes. Removing ancestor records alone preserved these four results and reduced the serial halfway checkpoint to 117,186 bytes. General Runic shapes may rely on ancestry. The timed variants retained it. [State reduction checks](ablation.ndjson)
3. **Appending changes reduces WAL while retaining a short restart path.** For the serial chain, the rolling design made 102 write requests and retained one row, yet generated 3,292 KiB of WAL. Append with snapshots every 25 also made 102 write requests. It generated 291 KiB of WAL and retained 101 rows before collection. Its terminal result took one read. Temporary journal rows can be deleted by execution ID while the terminal receipt remains accessible.

## Recovery proof

A normal return from the verifier requires the exact output and all 100 Action counters to match. Late references use Action 3 at Action 90. Returned effects from Actions 3, 50 and 90 keep their order. A Signal resumes a stored wait, an equal retry returns the same terminal result and a conflicting retry is rejected.

Each implementation also resumed in a new BEAM VM. The first VM stopped with 50 confirmed Actions. For each compact layout the database executed the real checkpoint statement, committed it, and returned SQLSTATE `08007` to the client. The second VM executed exactly Actions 51 through 100. It read the ordered terminal effects again after collecting the compact execution's temporary records. Interrupting before Action 50's write in a separate test caused Action 50 to execute twice. External operations that can occur in that interval still require an idempotency key or reconciliation.

## PostgreSQL measurements

The unit for WAL is KiB (1,024 bytes). WAL, query counts and rows are medians. Latencies use the nearest-rank p95. Recovery at 99 includes loading the saved work, finishing the Flow and returning. The current and paged implementations use the public Durable host. Rolling and both append implementations share a lighter synchronous Runic host. Compare their latency within that group to isolate the storage change.

| Design | Flow | n | Start p95 ms | Start WAL KiB | Recovery 99 p95 ms | Recovery reads | Result reads | Rows at finish | Cleanup SQL writes | Cleanup WAL KiB |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Current Jido | Serial | 20 | 3023.1 | 3,731 | 252.8 | 2135 | 509 | 811 | 812 | 107.7 |
| Current Jido | 16 KiB values | 20 | 3135.2 | 7,230 | 361.6 | 2333 | 509 | 811 | 812 | 212.3 |
| Current Jido | Nine chains + join | 20 | 2537.2 | 3,614 | 245.3 | 2112 | 511 | 795 | 796 | 106.2 |
| Current Jido | Concurrent join | 5 | 2946.0 | 3,627 | 243.4 | 2091 | 499 | 795 | 796 | 103.2 |
| 32-entry pages | Serial | 20 | 2961.2 | 2,017 | 243.7 | 2131 | 509 | 820 | 812 | 104.0 |
| 32-entry pages | 16 KiB values | 20 | 3089.5 | 5,514 | 358.3 | 2330 | 509 | 820 | 812 | 206.9 |
| 32-entry pages | Nine chains + join | 20 | 2585.7 | 1,985 | 251.2 | 2109.5 | 512 | 804 | 796 | 102.6 |
| 32-entry pages | Concurrent join | 5 | 3015.5 | 1,980 | 261.3 | 2090 | 499 | 804 | 796 | 102.6 |
| Rolling | Serial | 20 | 1329.8 | 3,292 | 21.6 | 1 | 1 | 1 | 3 | 0.1 |
| Rolling | 16 KiB values | 20 | 1439.5 | 5,271 | 59.1 | 2 | 1 | 101 | 3 | 55.9 |
| Rolling | Nine chains + join | 20 | 957.4 | 3,369 | 19.6 | 1 | 1 | 1 | 3 | 0.1 |
| Rolling | Concurrent join | 5 | 1342.8 | 3,157 | 32.9 | 1 | 1 | 1 | 3 | 0.1 |
| Append / 10 | Serial | 20 | 1261.6 | 473 | 21.8 | 2 | 1 | 101 | 3 | 15.3 |
| Append / 10 | 16 KiB values | 20 | 1389.1 | 2,293 | 61.3 | 3 | 1 | 201 | 3 | 71.3 |
| Append / 10 | Nine chains + join | 20 | 876.3 | 495 | 20.9 | 2 | 1 | 101 | 3 | 15.5 |
| Append / 10 | Concurrent join | 5 | 1232.0 | 406 | 29.9 | 2 | 1 | 99 | 3 | 13.3 |
| Append / 25 | Serial | 20 | 1230.9 | 291 | 22.0 | 2 | 1 | 101 | 3 | 10.1 |
| Append / 25 | 16 KiB values | 20 | 1404.4 | 2,088 | 64.5 | 3 | 1 | 201 | 3 | 66.0 |
| Append / 25 | Nine chains + join | 20 | 861.6 | 305 | 20.4 | 2 | 1 | 101 | 3 | 10.4 |
| Append / 25 | Concurrent join | 5 | 1218.9 | 229 | 30.0 | 2 | 1 | 99 | 3 | 8.2 |

The large-value pilot fetched binaries individually and retried inserts for known values. Batching the fetch and retaining verified digests reduced append / 25 recovery from 101 reads and 102 write requests to 3 reads and 3 write requests. Recovery p95 fell from 75.8 to 64.5 ms. All compact large-value measurements in the table use the corrected code. [Superseded large-value trials](large_restore_before.ndjson)

The main comparison used 20 measured runs per design and shape after warm-up. The supplemental concurrent workload used five, so its p95 is its slowest sample. It holds three concurrent Actions at a barrier until all three enter, then checks the joined result. Each compound Parallel component has one recovery boundary for its three child Actions.

[Method and reproduction](README.md) · [Raw measurements](measurements.ndjson) · [State representation](frontier.exs) · [PostgreSQL layouts](compact.exs)

