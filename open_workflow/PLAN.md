# Open Workflow Specification on Jido.Flow

Date: 2026-12-10

## Work contract

Mike Hostetler owns and accepts the result. Codex implements and checks it.
The decision is whether Jido can host Open Workflow Specification (OWS) 1.1.0
documents as ordinary Agent Flow routes and which gaps must close before a
core release can claim conformance. Keep the investigation and conformance
harness in this spike. Put runnable examples and the proven Plugin in Jido
if they use the normal authoring and execution boundaries. Local writes and
offline runs are in scope. The upstream source is read-only. The owner
retains the release decision.

| Task | Depends on | Result and acceptance evidence |
| --- | --- | --- |
| OWS-1 Research and plan | — | Pin the spec, inventory every CTK scenario, and map OWS semantics to current Jido contracts. |
| OWS-2 Lower documents | OWS-1 | Decode YAML/JSON, validate the accepted profile, and compile to normal Flow components. Prove order, branches, nesting, errors, and data shapes through Exec. |
| OWS-3 Adapt the upstream CTK | OWS-2 | Run unmodified Gherkin inputs and assertions. Report pass, unsupported, and unexpected failure for every case. |
| OWS-4 Integrate with Agents | OWS-2, OWS-3 | Expose a bundled opt-in Plugin and add an offline example. Prove that AgentServer runs the same Flow as Exec. |
| OWS-5 Verify and return | OWS-3, OWS-4 | Run the focused, authoring, example, architecture, and contract checks. Record remaining conformance and release gates. |
| OWS-6 Add scoped Flow execution | OWS-5 | Use one Flow component for nested execution, a failure handler, and first-success branch selection. Verify effect selection and loser cancellation. |
| OWS-7 Lower the last three cases | OWS-6 | Import the try body, catch body, and each competing branch as nested canonical Flows. Preserve the failure status, instance path, and handler binding. |
| OWS-8 Rerun and return | OWS-7 | Execute all 27 upstream scenarios, confirm the Agent route and stored format, and record the remaining profile limits. |

## Research baseline

- The [v1.1.0 release](https://github.com/open-workflow-specification/specification/releases/tag/v1.1.0)
  pins the [DSL](https://github.com/open-workflow-specification/specification/blob/v1.1.0/dsl.md),
  [reference](https://github.com/open-workflow-specification/specification/blob/v1.1.0/dsl-reference.md),
  [schema](https://github.com/open-workflow-specification/specification/tree/v1.1.0/schema)
  and [CTK](https://github.com/open-workflow-specification/specification/tree/v1.1.0/ctk)
  at commit `09ad1deea8a8bb9d34bfded261b14c054dcf92c7`. The tag has 27
  scenarios across 12 feature files. The CTK supplies Gherkin and step
  definitions in prose. Implementations supply execution and assertions.
- The spec requires jq with zero, one, or many outputs and faults if any part
  of the output stream fails. Jido.Expr has bounded single-value operators
  and no jq parser, stream, or equivalent null/path rules. Use real jq for
  the experiment. Keep Jido.Expr for the generated Boolean Flow guards.
- The CTK covers HTTP and OpenAPI calls, data filters, sequences, nested
  `do`, competing `fork`, `emit`, jq stream behavior, `for`, `raise`,
  `set`, `switch`, and `try`. It has no scenarios for `listen`, `wait`,
  `run`, durable restart, lifecycle interoperability, scheduling, or the
  full protocol matrix. Passing the kit alone cannot prove those behaviors.
- Jido already has validated data Flows, guarded Action Choices, portable
  references, output envelopes, and exact Plugin-contributed routes. Its
  Flow graph is acyclic. Choice selects one Action, and a nested Flow
  cannot suspend inside an authored component. Statechart bundling
  provides the placement and test pattern.
- The current search found upstream Java and other runtimes and an Elixir
  jq package that shells out and decodes one JSON value. No existing Elixir
  OWS 1.1.0 compiler to reuse was found. A separate runtime would require a
  second scheduler, fault model, and journal. Compile to native Flow nodes
  so the graph and Action boundaries remain observable in Jido.

## Implementation sequence

1. Validate document version, task shapes, unique names, branch targets,
   and scope rules before constructing any executable graph. Report
   unsupported features with the OWS document path. Keep source names as
   strings. Preserve task order in the source, then sort the validated
   control edges for execution. Reject cycles as a documented profile limit.
2. Lower each finite scope into a chain of Flow components. A Choice checks
   the active task in the preceding result. The selected Action performs one
   task operation. Other Choices forward the result unchanged. Give nested
   scopes explicit entry and exit components. Keep workflow output, current
   input, context, and scope frames as data in component results. Use the
   Flow engine for traversal, ordering, validation, and faults.
3. Exercise `set`, `do`, `switch`, `raise`, `if`, data filters,
   and named jumps. Lower a bounded single-task `for` to native Reduce.
   Map `emit` to a Signal Directive. Bridge custom `call` names to
   explicitly configured application Actions. Give workflow outputs an
   explicit envelope when the JSON root is scalar, list, or null. Keep
   task paths on faults.
4. Use a jq subprocess for trusted workflow definitions. Pass values on
   stdin, clear inherited environment, cap elapsed time and output size,
   and consume the complete stream. Never read an expression from input.
   Measure the subprocess and graph costs before selecting a production
   jq integration.
5. Give the Flow module authoring path a compile-time OWS import. Try the
   existing Flow Extension API first. Add a general Flow capability only if
   a concrete probe fails. Derive an Agent Signal route to the generated
   Flow module with the Plugin. Return results through a normal route reply.
6. Adapt each upstream CTK step in the spike. Assert task order from active
   task telemetry. Record fixture provenance and classify each case. Use
   deterministic local fixtures for any service semantics under test and
   identify their boundaries. Run the ordinary Jido checks after integration.

## Release questions

| Question | Check |
| --- | --- |
| Does an OWS definition execute directly as a Flow? | Inspect canonical nodes, run Exec and AgentServer, and check active task order. |
| Can a branch execute an unselected Action or hide an invalid target? | Check unreachable calls, first-match and default branches, missing targets, and cyclic edges. |
| Are data transformations and errors faithful? | Run the upstream jq cardinality cases, scalar data filters, and explicit raise. Add negative tests for runtime data, skipped tasks, and nested scope exits. |
| Will the design extend to durable workflows? | Inventory waits, CloudEvents matching, retry and catch, loop state, fork cancellation, and restart evidence. File each gap under its owning boundary. |
| Can core carry the runtime dependencies? | Record subprocess limits, test an offline Agent, and identify the production jq and connector decisions. |

The compatibility boundary is additive in Jido. Existing Flow and Agent
authoring remain compatible. No cross-package API migration or release
order is expected. The spike is the acceptance record for the experiment.
