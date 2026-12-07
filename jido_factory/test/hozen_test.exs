defmodule JidoFactory.HozenTest do
  use ExUnit.Case, async: false

  alias Jido.Factory
  alias JidoFactory.{Game, Hozen, Stores}
  alias JidoFactory.Game.AgentPlayer
  alias JidoFactory.Hozen.Stations.Triage

  setup do
    start_supervised!(JidoFactoryWeb.Endpoint)
    {:ok, id} = Hozen.start(clock: :manual)
    on_exit(fn -> JidoFactory.Factories.stop(id) end)
    {:ok, factory: id}
  end

  defp run(factory, seconds), do: for(_ <- 1..seconds, do: Factory.advance(factory, 1))

  test "triage gives a prompt, a typed action, or no next step" do
    bot = %{kind: "pull_request", author: "dependabot[bot]", mode: "maintained"}

    assert {:approval, "pull_request.merge", "DependabotGreenCI"} =
             Triage.next_step(Map.merge(bot, %{ci: "passed", scope: "patch"}))

    assert {:none, "no_recommendation", _} =
             Triage.next_step(Map.merge(bot, %{ci: "passed", scope: "major"}))

    assert {:prompt, "agent.repair_pull_request", _} =
             Triage.next_step(Map.merge(bot, %{ci: "failed", scope: "patch"}))

    assert {:none, "monitored", _} =
             Triage.next_step(
               %{bot | mode: "monitored"}
               |> Map.merge(%{ci: "passed", scope: "patch"})
             )

    assert {:approval, "workflow_run.rerun_failed_jobs", _} =
             Triage.next_step(%{kind: "default_branch_ci", ci: "failed", mode: "maintained"})

    # Hozen has no agent path for a security case.
    security = %{kind: "dependency_vulnerability", mode: "maintained"}
    assert {:none, "review_security_finding", _} = Triage.next_step(security)

    assert {:prompt, "agent.fix_dependency", _} =
             Triage.next_step(Map.put(security, :security_prompt, true))

    assert {:none, "within_policy", _} = Triage.next_step(%{kind: "issue", mode: "maintained"})

    assert {:prompt, "agent.resolve_issue", _} =
             Triage.next_step(%{
               kind: "issue",
               mode: "maintained",
               disposition: "decision_required"
             })
  end

  test "most cases stay open, and a few are worked and verified", %{factory: factory} do
    run(factory, 110)
    snapshot = Factory.snapshot(factory)

    # The first delivery is a Dependabot patch update of jido with green checks.
    merged = Stores.fetch(Stores.HozenCase, "HZ-1")
    assert merged.state == "Verified: pr_merged"
    assert merged.data.operation == "pull_request.merge"
    assert merged.data.rule == "DependabotGreenCI"
    assert merged.data.handoff == "owner"

    # A security case has no next step. It stays open.
    assert Stores.fetch(Stores.HozenCase, "HZ-2").state =~ "Open."

    # A pull request with a failed check gets a prompt for an agent session.
    repaired = Stores.fetch(Stores.HozenCase, "HZ-3")
    assert repaired.data.handoff == "agent_session"
    assert repaired.state == "Verified: checks_passed"

    assert snapshot.counters[:watching] > snapshot.counters[:verified]
    assert snapshot.counters[:verified] >= 2
  end

  test "a monitored repository never gets a next step", %{factory: factory} do
    run(factory, 75)
    docs = Enum.find(Stores.list(Stores.HozenCase), &(&1.data.repo == "jido_docs"))
    assert docs.state =~ "monitored"
    refute Map.has_key?(docs.data, :operation)
  end

  test "the agents walk to the repository to do the work", %{factory: factory} do
    :ok = Factory.gates(factory, :manual)
    JidoFactoryWeb.Endpoint.subscribe(Game.topic(factory))

    for role <- [:reviewer, :operator, :coder] do
      {:ok, _pid} =
        start_supervised(
          {AgentPlayer,
           factory: factory, role: role, patience: 0.0, speed: 60.0, home: {9.0, 6.0}},
          id: role
        )
    end

    for _ <- 1..120, do: Factory.advance(factory, 1) && Process.sleep(20)

    # The owner approves a typed action. The Operator does it at the repository.
    assert_received %Phoenix.Socket.Broadcast{
      event: "event",
      payload: %{text: "Reviewer decided accept for HZ-1 at Hand off", kind: "agent"}
    }

    assert_received %Phoenix.Socket.Broadcast{
      event: "event",
      payload: %{text: "Operator did pull_request.merge for jido#401 at jido", kind: "agent"}
    }

    # A coding agent takes a prompt and does the work at the repository.
    assert_received %Phoenix.Socket.Broadcast{
      event: "event",
      payload: %{text: "Coding agent decided accept for HZ-3 at Hand off", kind: "agent"}
    }

    assert_received %Phoenix.Socket.Broadcast{
      event: "event",
      payload: %{
        text: "Coding agent did agent.repair_pull_request for req_llm#407 at req_llm",
        kind: "agent"
      }
    }
  end
end
