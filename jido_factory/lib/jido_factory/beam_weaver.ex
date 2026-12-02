defmodule JidoFactory.BeamWeaver do
  @moduledoc """
  BeamWeaver's work-order flow as a `Jido.Blueprint`, with real Git work.

  The flow is the coding path of `BeamWeaver.Flows.WorkOrder`: open a
  checkout, run the harness steps, check and commit the candidate, wait for a
  review decision, and deliver with a fast-forward merge. The Foreman admits
  one work order at a time, as in BeamWeaver.

  Each station runs real `git` commands in a repository that this module
  makes under `tmp/`. The harness steps are local file work. BeamWeaver calls
  Claude Code or Codex there. This spike calls no model.

  This module is also the driver of the Factory: it names the items, and it
  reads the real commits of the repository for the branch rail.
  """

  alias Jido.Factory
  alias JidoFactory.BeamWeaver.Git

  defmodule Blueprint do
    @moduledoc "The Blueprint of BeamWeaver's work-order flow."
    use Jido.Blueprint, name: "beam_weaver_work_order"

    alias JidoFactory.Agents.Foreman
    alias JidoFactory.BeamWeaver.Stations

    types do
      item(:order, resource: JidoFactory.Stores.BeamWeaverOrder)
      item(:commit, external: :git)
    end

    zone :studio, name: "Studio" do
      source(:studio, name: "Studio", emits: :order, signal: "beam_weaver.order.started")
    end

    zone :factory, name: "BeamWeaver factory" do
      agent(:foreman,
        module: Foreman,
        limit: 1,
        routes: ["factory.admit", "factory.release", "factory.limit"]
      )

      store(:orders, type: :order)

      flow :work_order, accepts: :order, admit: :foreman do
        queue(:ready,
          owner: :foreman,
          records: "WorkOrder",
          doc:
            "Orders wait for the Foreman. BeamWeaver admits one work order at a time for the shared execution resource."
        )

        station(:open_checkout,
          action: Stations.OpenCheckout,
          by: :agent,
          records: "Run, base revision",
          doc:
            "Checks that the repository is clean, records the base revision, and adds a detached Git worktree for this run."
        )

        station(:plan,
          action: Stations.Plan,
          by: :agent,
          operator: "Local harness, role: plan",
          records: "Evidence note",
          doc:
            "The harness step with the plan role. BeamWeaver calls Claude Code or Codex here. This spike writes a fixed plan from the order."
        )

        station(:implement,
          action: Stations.Implement,
          by: :agent,
          operator: "Local harness, role: implement",
          records: "Candidate change",
          doc:
            "The harness step with the implement role. This spike writes the file that the order names into the checkout."
        )

        station(:check,
          action: Stations.Check,
          by: :agent,
          records: "Check evidence, candidate commit",
          doc:
            "Stages the change, runs git diff --check, and commits the candidate in the checkout. A failed check stops the run."
        )

        queue(:reviewq,
          name: "Review queue",
          owner: :foreman,
          records: "Run (waits for review)",
          doc: "The candidate waits for a person."
        )

        gate(:review,
          await: "beam_weaver.review.decided",
          then: Stations.Review,
          by: :person,
          outcomes: ["approve", "reject"],
          otherwise: :rejected,
          records: "Review decision, evidence",
          doc:
            "A person reads the patch and decides. The same event name as in BeamWeaver closes the Durable wait."
        )

        station(:deliver,
          action: Stations.Deliver,
          by: :agent,
          effect: true,
          emits: :commit,
          to: :repository,
          records: "Delivery receipt",
          doc:
            "Checks that the branch is at the base revision, then merges the candidate with --ff-only. The output is one commit on the branch."
        )

        sink(:output,
          name: "Delivered",
          records: "WorkOrder (delivered)",
          doc: "The order has a commit on the branch and a receipt."
        )

        sink(:rejected,
          name: "Rejected",
          records: "WorkOrder (rejected)",
          doc: "The reviewer rejected the candidate. Nothing was delivered."
        )
      end
    end

    zone :repository, name: "Project repository" do
      branch(:project,
        name: "project · main",
        repo: "project",
        ref: "main",
        connect: Jido.Connect.GitHub
      )
    end

    layout do
      place(:studio, at: {0, 2})
      place(:orders, at: {12, 3.5})
      place(:ready, at: {2, 2})
      place(:open_checkout, at: {4, 2})
      place(:plan, at: {6, 2})
      place(:implement, at: {8, 2})
      place(:check, at: {10, 2})
      place(:reviewq, at: {10, 5})
      place(:review, at: {8, 5})
      place(:deliver, at: {6, 5})
      place(:output, at: {3, 5})
      place(:rejected, at: {8, 6.9})
      place(:project, at: {6, 8.1})
    end
  end

  defmodule Agent do
    @moduledoc "The Factory Agent that runs the BeamWeaver Blueprint."
    use Jido.Factory,
      name: "beam_weaver_factory",
      blueprint: JidoFactory.BeamWeaver.Blueprint,
      driver: JidoFactory.BeamWeaver,
      floor: JidoFactory.BeamWeaver.Floor
  end

  # ---------------------------------------------------------------- lifecycle

  @doc "The ID of the running BeamWeaver Factory Agent, or nil."
  def factory, do: :persistent_term.get({__MODULE__, :factory}, nil)

  @doc "The path of the Git repository of the running factory."
  def repository, do: :persistent_term.get({__MODULE__, :repository}, nil)

  @doc """
  Makes a new Git repository under `tmp/` and starts the Factory Agent on it.
  """
  def start(runtime \\ []) do
    id = "beam_weaver-#{System.unique_integer([:positive])}"
    repository = Path.expand(Path.join(["tmp", "beam_weaver", id, "project"]))

    with :ok <- Git.init(repository) do
      :persistent_term.put({__MODULE__, :repository}, repository)
      runtime = Keyword.merge([pubsub: JidoFactory.PubSub, topic: "factory:" <> id], runtime)
      {:ok, ^id} = Factory.start(JidoFactory.Jido, Agent, id: id, runtime: runtime)
      :persistent_term.put({__MODULE__, :factory}, id)

      JidoFactory.Factories.put(id, %{
        title: "BeamWeaver work orders",
        about:
          "BeamWeaver's work-order flow as a Blueprint. Each station runs real git commands in #{Path.relative_to_cwd(repository)}. The harness steps are local file work, with no model.",
        demo: false,
        path_field: true,
        data: %{repository: repository},
        samples: samples()
      })

      {:ok, id}
    end
  end

  def samples do
    [
      %{
        title: "Add a release note",
        path: "notes/release.md",
        text: "# Release\n\nRun the tests before the release.\n"
      },
      %{
        title: "Add a config example",
        path: "config/example.exs",
        text: "import Config\n\nconfig :demo, mode: :sample\n"
      },
      %{
        title: "Note with trailing spaces",
        path: "notes/spaces.md",
        text: "This line ends with spaces.   \n"
      },
      %{
        title: "Add a changelog",
        path: "CHANGELOG.md",
        text: "# Changelog\n\n- Added the release note.\n- Added the config example.\n"
      }
    ]
  end

  # ------------------------------------------------------------------ driver

  def sources(_summary, memo), do: {[], memo}

  def decorate(%{type: :order} = item, n), do: %{item | id: "BW-#{n}", label: "BW-#{n}"}
  def decorate(item, _n), do: item

  def decide(_step, _item), do: %{decision: "approve"}

  @doc "The real commits of each branch, for the rail on the floor."
  def branches(_blueprint) do
    case repository() && Git.log(repository()) do
      commits when is_list(commits) -> %{"project" => commits}
      _ -> %{}
    end
  end
end
