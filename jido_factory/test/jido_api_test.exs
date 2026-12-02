defmodule JidoFactory.JidoApiTest do
  @moduledoc "Checks the Jido calls that the Factory depends on."
  use ExUnit.Case, async: false

  alias Jido.{AgentServer, Durable, Signal}
  alias Jido.Blueprint.Lower
  alias JidoFactory.Agents.Foreman

  @jido JidoFactory.Jido

  test "the Foreman agent admits to its limit and releases" do
    {:ok, pid} =
      Jido.start_agent(@jido, Foreman,
        id: "foreman-api-test-#{System.unique_integer([:positive])}"
      )

    :ok = AgentServer.await_ready(pid)

    assert {:ok, %{status: :committed}} =
             AgentServer.call(pid, Foreman.limit_signal!(%{limit: 1}))

    assert {:ok, %{status: :committed}} = AgentServer.call(pid, Foreman.admit_signal!(%{id: "a"}))
    assert {:ok, %{status: :failed}} = AgentServer.call(pid, Foreman.admit_signal!(%{id: "b"}))

    assert {:ok, %{status: :committed}} =
             AgentServer.call(pid, Foreman.release_signal!(%{id: "a"}))

    assert {:ok, %{status: :committed}} = AgentServer.call(pid, Foreman.admit_signal!(%{id: "b"}))
  end

  test "a gate is a Durable wait that a Signal closes" do
    {:ok, flow} = Lower.gate(%{kind: :gate, id: :review, await: "work.review"})
    id = "gate-test-#{System.unique_integer([:positive])}"

    start =
      Signal.new!("factory.gate.opened", %{item_id: "WO-1"}, id: id <> ":open", source: "/test")

    assert {:ok, %{state: :waiting, waits: [wait], ref: ref}} =
             Durable.start(@jido, flow, start, id: id)

    assert [%{event: "work.review", match: %{item_id: "WO-1"}}] = wait.options

    decide =
      Signal.new!("work.review", %{item_id: "WO-1", decision: "approve"},
        id: id <> ":decision",
        source: "/test"
      )

    assert {:ok, %{state: :completed}} = Durable.signal(@jido, ref, wait.id, decide)
    assert {:ok, %{decision: "approve"}} = Durable.result(@jido, ref)
  end
end
