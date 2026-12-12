# Open Workflow Specification spike

The spike tests whether Jido Agents can run Open Workflow Specification
(OWS) 1.1.0 documents through their normal Flow execution path.

- [Work plan](PLAN.md)
- [Results and release gaps](RESULTS.md)
- [Jido Plugin guide](../../jido_core/jido/guides/built-in-plugins/open-workflow.md)

## Run the checks

Use the sibling Jido checkout and install jq on the execution host. From
the Jido repository root, run:

```sh
MIX_ENV=test mix run ../../spikes/open_workflow/test/run.exs
MIX_ENV=test mix run ../../spikes/open_workflow/test/measure.exs
```

The CTK adapter runs all 27 original Gherkin scenarios in ExUnit. It checks
completion, faults, output values and shapes, and active task order.
The HTTP, OpenAPI, and HTTP error cases use local test Actions. See the
[fixture record](fixtures/ctk/README.md).
