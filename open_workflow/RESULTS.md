# Open Workflow Specification on Jido.Flow

Date: 2026-12-10  
Status: Checked experimental implementation. Owner acceptance remains open.

## Finding

OWS 1.1.0 can serve as an authoring format for a bounded class of Jido Agent
workflows. The same document lowered to equal canonical Flow values through
the data importer and the compile-time Flow Extension. A core Plugin mounts
the Flow module on an exact Signal route. The AgentServer example ran both
branches and returned the same data as Exec. The batch example exposed a
native Reduce component and returned an ordered list. Jido's standalone
durable entry point saved a completed imported Flow and read its result.
The Flow codec also restored and ran an imported Flow with an explicit
Catalog. The compiler uses JSON string keys for its generated task parameters
and references so the standard codec can store them.

The compiler sorts task destinations before building a static chain of Flow Choices. The
active task runs through a normal Action boundary. An unselected component
passes the preceding result forward. A nested `do` uses explicit entry and
exit components. Try and competing fork use one new Flow component, Scope.
It runs nested Flows through the existing execution boundary. Emit builds
a Jido Signal and returns a normal Directive.
AgentServer owns the Turn commit and the dispatch boundary.

## Pinned upstream checks

The [v1.1.0 specification](https://github.com/open-workflow-specification/specification/tree/v1.1.0)
and [conformance kit](https://github.com/open-workflow-specification/specification/tree/v1.1.0/ctk)
are pinned to `09ad1deea8a8bb9d34bfded261b14c054dcf92c7`. A recursive diff
matched all 12 vendored feature files with that checkout. The harness uses
upstream input documents, expected outputs and faults, and task-order
assertions. It observes active task starts through telemetry.

| Feature | Native | Local transport |
| --- | ---: | ---: |
| Branch competition | 1 | 0 |
| HTTP and OpenAPI calls | 0 | 6 |
| Data flow | 1 | 2 |
| Composite sequence | 1 | 0 |
| Emit | 1 | 0 |
| jq expressions | 5 | 0 |
| Implicit and explicit control flow | 2 | 0 |
| For | 1 | 0 |
| Raise | 1 | 0 |
| Set | 1 | 0 |
| Switch | 3 | 0 |
| Try and catch | 0 | 2 |
| **Total** | **17** | **10** |

All 27 upstream scenarios passed. The 10 local transport cases prove Action
registry execution and OWS input/output handling. The HTTP Action tests Req
against a local Plug and verifies URI substitution, request parameters,
headers, basic authentication, content decoding, and a real fixture response
with an HTTP 404 status. The same 404 takes the matching catch path and
faults when the filter specifies 503. The OpenAPI fixture
resolves two fixed operation IDs to that same HTTP Action. This evidence
covers the fixture boundary, with live transport and OpenAPI document
resolution still untested.

## Gaps and ownership

| Area | Evidence | Work needed for wider compatibility |
| --- | --- | --- |
| `fork` | Scope selects the first successful branch, cancels owned losing work, and returns only winner effects. All-failure order is deterministic. | Implement the ordered noncompeting form and verify recovery after interruption. |
| `try`, `catch`, and retries | Scope runs the failure Flow after a fault. The importer applies static error filters and binds the error document in the handler. | Add expression filters, retry policies, and recovery checks across the scope boundary. |
| Larger loops and named cycles | An acyclic Flow handles named jumps. A native Reduce folds one Action at a time. | Use a bounded scoped Flow body for multi-task loops. Define what happens at iteration limits and after interruption. |
| Waits and listeners | Native Flow `timer` and `await` are host-aware. Immediate Exec rejects waits. A nested Flow cannot suspend inside an authored component. | Define wait correlation and durable resume first. Verify OWS event cardinality and time behavior through AgentServer. |
| Events and recovery | Emit produces a normal post-commit Signal Directive. The durable check covered completed read and resume via ETS. | Verify dispatch after recovery, lifecycle events, event error handling, and duplicate delivery before making interoperability claims. |
| jq | Real jq passed zero, one, many, null, and late-error cases. The prototype starts one subprocess per expression. | Compare an isolated execution pool or another maintained jq integration. Pin the runtime version and measure bounded resource use. |
| Protocols and validation | The registry links calls to Jido Actions. The importer validates its accepted shape. The official Draft 2020-12 schema and required protocol matrix are broader. | Validate workflow and task schemas. Add conformance evidence for HTTP, OpenAPI, A2A, AsyncAPI, gRPC, MCP, and the remaining authorized connectors. |
| Schedules and `run` | The CTK has no scenarios for either feature. The compiler rejects them. | Design host scheduling and controlled execution adapters with separate acceptance tests. |

OWS 1.1.0 adds MCP and A2A calls, which make Signal-triggered workflows a
good fit for Agent applications. Each registered Action keeps its normal
Jido input and output contracts. The prototype does not configure a network
connector by name from an external document. [Upstream release details](https://open-workflow-specification.org/blog/releases/release-110/)

## Local execution cost

The initial spike [measurement script](test/measure.exs) checked output and recorded the
median of seven `Jido.Exec.run/2` calls after one warm-up call. The local run
used macOS arm64, Elixir 1.20.5, OTP 29, and jq 1.7.1 (Apple build). The
times include normal Exec preparation. Each jq case evaluates one expression
per task. The other Jido checks shared the host during this measurement.

| Tasks | Flow components | Literal median | jq median |
| ---: | ---: | ---: | ---: |
| 1 | 3 | 2.17 ms | 12.59 ms |
| 10 | 12 | 8.20 ms | 124.49 ms |
| 50 | 52 | 138.59 ms | 803.50 ms |

The graph grew by one component per task in this sequence. The subprocess
profile added visible execution cost even with one expression per task.
These measurements describe the local experiment.

## Initial spike Jido checks

| Check | Result |
| --- | --- |
| Open Workflow contract | Eight tests passed and covered all three obligations. |
| Built-in capability examples | 31 tests passed, including four new Open Workflow example tests. |
| Authoring suite | Eight tests passed. |
| Static quality | `mix quality` passed. Reach reported advisory smells. Covenant and Reach agreed on 62 components and 400 module claims. |
| Full CI test alias | The first stage passed 3,385 of 3,386 checks. The concurrent durable AgentServer delivery test timed out. It also timed out by itself on a clean archive of `f5485ea1`. The alias stopped before the other stages. |
| Repository contract gate | Covenant recorded coverage for all 307 active obligations. The suite passed 3,386 of 3,387 checks and returned a failure after the durable handoff test timed out. That test passed in isolation on both checkouts. |

## Scope follow-up checks

| Check | Result |
| --- | --- |
| Upstream CTK | Passed all 27 cases against the unchanged feature files. |
| Flow, Exec, and Open Workflow | 672 tests passed. The 11 targeted Scope and Open Workflow tests also passed on the final check. |
| Authoring and built-in capabilities | Eight authoring tests and 31 example tests passed. |
| Exec load | Three tests passed. |
| Static quality | `mix quality` passed, including the Reach architecture check and Covenant alignment. |
| Focused contracts | Eleven tests passed and covered all four obligations in scope. |
| Full CI test alias | The first run hit two Agent timing failures and the old DSL declaration count. The updated count passed in the Flow suite. Both Agent tests passed in isolation on the current and original checkouts. |
| Repository contract gate | Covenant recorded coverage for all 308 obligations. The suite passed 3,389 of 3,390 checks and returned a failure after a ReAct review-wait check timed out. That test passed in isolation on the current and original checkouts. |

The focused tests started two competing branch processes, returned the
winner's effects, and confirmed the slower process was down. A separate
test forced the second declared branch to fail first and verified that the
all-failure result still used the first branch's error. Both race tests
passed on 21 consecutive runs. The Agent route
compiled and ran both kinds of scopes. The catch binding remained available
inside a Reduce loop. The stored JSON round trip preserved the nested Flow
branches and handler. Exec discarded the effect from the faulted try body.

## Work record

- OWS-1 through OWS-5 returned checked results. The plan, pinned fixtures,
  harness, Plugin, two examples, and proposed ADR are available for review.
- Initial CTK checks found a false cycle from an unconditional skip edge,
  a missing object output filter, and an absent CloudEvent timestamp. The
  compiler now adds skip edges only for guarded tasks, accepts object
  filters, and sets the event timestamp. All affected cases passed on rerun.
- The first hosted example lacked the Agent reply source. The first durable
  check lacked a stable instance namespace. The corrected checks passed
  with the standard Jido configuration fields.
- OWS-6 through OWS-8 returned self-checked results. The first stored Scope
  check found a raw Flow reference in encoded parameters. The codec now
  encodes those parameters as normal Flow expressions. The next broad run
  identified the old DSL declaration count and a short test receive timeout.
  The updated checks passed on rerun.
- A full OWS conformance claim remains an owner decision after the open
  runtime and interoperability checks pass.
