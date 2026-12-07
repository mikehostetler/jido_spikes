# Which 100-Action design to ship

Use the journal with a full checkpoint every 25 confirmed authored components as the PostgreSQL implementation candidate. Keep the real Jido worker. Give each operation a database lock and a writer token. The default release needs a reader for existing executions and load tests for the ownership connection pool.

## PostgreSQL comparison

The real journal reduced median serial WAL from 3,738 to 341 KiB (91%) and write requests from 1,618 to 106 (93%). Recovery after Action 99 used 13 reads and took 155.0 ms at p95. Current Durable used 2,135 reads and took 405.4 ms. The 16 KiB workload produced 2,158 KiB of WAL, down from 7,222 KiB (70%). The journal had the lowest WAL of the three public API storage layouts and the additional native-checkpoint control across all four workloads.
| Design | Flow | Runs | Start p95 ms | Start WAL KiB | SQL writes | Resume after 99 p95 ms | Resume reads | Result reads | Rows before cleanup | Cleanup WAL KiB |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Current Durable | Serial | 20 | 3,982.8 | 3,738 | 1618 | 405.4 | 2135 | 508.5 | 811 | 108.5 |
| Current Durable | 16 KiB values | 20 | 3,868.7 | 7,222 | 1618 | 485.6 | 2333 | 509 | 811 | 212.4 |
| Current Durable | Nine branches and join | 20 | 3,977.4 | 3,606 | 1586 | 468.3 | 2112 | 511 | 795 | 106.2 |
| Current Durable | Three concurrent Actions and join | 5 | 3,734.7 | 3,623 | 1586 | 344.0 | 2093 | 499 | 795 | 106.0 |
| Paged fact index | Serial | 20 | 4,768.1 | 2,023 | 1618 | 525.2 | 2131 | 509 | 820 | 104.2 |
| Paged fact index | 16 KiB values | 20 | 4,141.7 | 5,516 | 1618 | 540.2 | 2329 | 509 | 820 | 207.7 |
| Paged fact index | Nine branches and join | 20 | 3,163.8 | 1,984 | 1586 | 432.0 | 2108.5 | 510.5 | 804 | 102.9 |
| Paged fact index | Three concurrent Actions and join | 5 | 3,401.9 | 1,993 | 1586 | 467.2 | 2089 | 499 | 804 | 102.6 |
| Journal / 25, real API | Serial | 20 | 3,743.1 | 341 | 106 | 155.0 | 13 | 1 | 105 | 10.8 |
| Journal / 25, real API | 16 KiB values | 20 | 5,093.9 | 2,158 | 206 | 253.5 | 16 | 1 | 205 | 66.8 |
| Journal / 25, real API | Nine branches and join | 20 | 3,615.2 | 355 | 106 | 178.8 | 13 | 1 | 105 | 11.3 |
| Journal / 25, real API | Three concurrent Actions and join | 5 | 2,812.2 | 281 | 104 | 112.6 | 13 | 1 | 103 | 9.0 |
| Journal / 25, every Runic checkpoint | Serial | 5 | 3,481.5 | 902 | 507 | 124.3 | 13 | 1 | 506 | 33.4 |
| Journal / 25, every Runic checkpoint | 16 KiB values | 5 | 3,297.9 | 2,735 | 607 | 201.6 | 16 | 1 | 606 | 90.1 |
| Journal / 25, every Runic checkpoint | Nine branches and join | 5 | 2,999.3 | 881 | 499 | 152.5 | 13 | 1 | 498 | 32.8 |
| Journal / 25, every Runic checkpoint | Three concurrent Actions and join | 5 | 3,877.8 | 837 | 497 | 180.6 | 13 | 1 | 496 | 31.2 |
| Rolling, compact host | Serial | 20 | 1,498.5 | 3,291 | 102 | 29.1 | 1 | 1 | 1 | 0.1 |
| Rolling, compact host | 16 KiB values | 20 | 1,869.3 | 5,264 | 202 | 82.1 | 2 | 1 | 101 | 56.0 |
| Rolling, compact host | Nine branches and join | 20 | 1,221.0 | 3,333 | 102 | 20.2 | 1 | 1 | 1 | 0.1 |
| Rolling, compact host | Three concurrent Actions and join | 5 | 1,377.1 | 3,157 | 100 | 32.9 | 1 | 1 | 1 | 0.1 |
| Journal / 10, compact host | Serial | 20 | 1,623.1 | 472 | 102 | 30.1 | 2 | 1 | 101 | 15.1 |
| Journal / 10, compact host | 16 KiB values | 20 | 2,069.1 | 2,275 | 202 | 83.2 | 3 | 1 | 201 | 71.5 |
| Journal / 10, compact host | Nine branches and join | 20 | 1,318.1 | 483 | 102 | 32.9 | 2 | 1 | 101 | 15.5 |
| Journal / 10, compact host | Three concurrent Actions and join | 5 | 1,667.4 | 413 | 100 | 42.1 | 2 | 1 | 99 | 13.6 |
| Journal / 25, compact host | Serial | 20 | 1,521.6 | 289 | 102 | 27.1 | 2 | 1 | 101 | 10.0 |
| Journal / 25, compact host | 16 KiB values | 20 | 1,591.8 | 2,082 | 202 | 77.1 | 3 | 1 | 201 | 66.0 |
| Journal / 25, compact host | Nine branches and join | 20 | 1,108.1 | 311 | 102 | 23.6 | 2 | 1 | 101 | 10.7 |
| Journal / 25, compact host | Three concurrent Actions and join | 5 | 1,493.0 | 229 | 100 | 36.3 | 2 | 1 | 99 | 8.3 |

WAL means PostgreSQL write-ahead log. The table gives medians for WAL, row and SQL counts, and nearest-rank p95 for latency. Start includes the entire operation through its terminal status. Resume includes recovery from 99 completed physical Actions, the final Action, and the returned status. A result read is a separate public call. Cleanup removes all records including the receipt. Serial, large-value and nine-branch cases use 20 samples after a warm-up. The concurrent case and the extra real-worker checkpoint-frequency control use five. Their p95 is the slowest measured run. The table gives elapsed times on one development machine. Separate development probes also used the host for portions of the baseline and paged blocks. They used their own databases. Use the independent checks below to interpret small latency differences. [Raw observations](comparison.ndjson)

## Start latency on a fresh database

For 16 KiB values, median start time improved from 3.38 to 2.93 seconds in the 20-run comparison, while p95 increased from 3.87 to 5.09 seconds. The separate five-run repeat reversed that p95 result. Its slowest starts were 3.42 seconds for current Durable and 2.67 seconds for the journal. The repeat reproduced the WAL reduction (7,217 to 2,158 KiB) and lower recovery p95 (446.7 to 150.4 ms). On serial inputs, the five-run repeat recorded 3,732 versus 340 KiB of WAL and 452.2 versus 136.7 ms recovery p95. These results support the storage and recovery decision. More runs under representative load are needed to predict large-payload start p95. [Serial repeat](serial-repeat.ndjson) · [16 KiB repeat](large-repeat.ndjson)

The main table contains 410 measurements across seven designs. The two follow-up comparisons add 20 measurements. Each measured sample checks both a new execution and a separate interrupted execution.

## Which boundaries require a write

The serial Flow had 102 journal rows. One row stored the initial runnable state, 100 stored authored completions, and one stored the settled output. Rows at component counts 25, 50, 75 and 100 contained full checkpoints. The terminal receipt was a separate write. At Action 99 there were exactly 24 changes after checkpoint 75. In the concurrent fixture three child Actions formed one authored Parallel component. After 99 physical Actions the committed component count was 97. After the final join it was 98. [Observed journal layout](layout.ndjson)

The alternative real-worker control saved changes at every native checkpoint. It retained 503 serial journal rows and replayed 99 tail rows at Action 99 in the layout probe. Its measured serial start generated 902 KiB WAL and 507 write requests. These extra writes came from the compiler's internal Runic steps. The authored-boundary candidate leaves those events in the worker until a durable boundary. It checks worker admission before it reads the graph so a completion cannot race the decision to dispatch the next Action. The pending journal tail and the number of SQL round trips can differ. One indexed query returns the snapshot and all its tail rows.

## Ownership

On one BEAM node, competing start, resume and Signal calls returned busy. A different execution could proceed. Killing the owner terminated its Action and allowed another caller to resume. On two independent BEAM VMs sharing PostgreSQL, the unmodified baseline permitted both owners to enter the same first Action. The journal candidate returned `:execution_busy` in the second VM. It admitted that VM after the first owner died.

Disconnecting the lock-holder's PostgreSQL session exposed a different fault. A second VM could take ownership while the first Action was still in flight. With only the lock, the former owner wrote the next journal revision and entered Action 2. With the writer-token check, PostgreSQL rejected its completion and the revision stayed unchanged. The new owner could recover and finish the Flow. Both VMs could enter the unconfirmed Action. An external effect in that Action still needs an idempotency key or reconciliation. [Ownership checks](checks.ndjson) · [Same test with the token check removed](unfenced.ndjson)

## Deadlines

The existing operation tests verified that an expired call starts no work, progress uses a single deadline, timeout stops the Action, and the caller's mailbox has no late progress messages. The spike also held the reply to a committed checkpoint at Action 50 until the operation deadline expired. The call returned a retryable timeout. The next call began at Action 51 and finished the Flow. The counters showed one execution of every Action. Concurrent status and result reads left the registered owner and committed journal bytes intact. [Deadline checks](checks.ndjson)

## Recovery after a lost acknowledgment

At Action 50 the database committed a full checkpoint. At Action 51 it committed a delta. In each journal test, PostgreSQL returned SQLSTATE `08007` after committing. The public call returned an indeterminate persistence error and stopped at that Action. A new BEAM VM read the same database and began at Action 51 or 52 respectively. It returned the effects from Actions 3, 50 and 90 in order. The baseline control discarded the adapter's successful reply after the committed batch count.

The before-commit controls restarted at Action 50 or 51 itself. They establish the boundary of the replay guarantee. Once the terminal receipt exists, reclaiming temporary rows preserves result, status, idempotent start and resume, equal Signal retry and rejection of a conflicting Signal. [Recovery checks](checks.ndjson)

## Release limits

The baseline passed all 19 upstream public API and operation tests on PostgreSQL. The journal passed 16 applicable tests. Three tests address the legacy batch layout directly, including a halted event injected into its internal stream. The spike separately checked committed-state reads, wait inputs, timer deadlines, journal cleanup and refusal to execute an old reference without a compatible reader.

This experiment uses one PostgreSQL server, a four-connection ownership pool and the Term codec. External failover, admission when the pool is full, general Runic graph shapes, tool execution receipts and live cross-node collection need further checks before general release. Each live operation holds one ownership connection. The measurements include the writer token checks, independent session lock and durable commits. [Method and reproduction](README.md)
