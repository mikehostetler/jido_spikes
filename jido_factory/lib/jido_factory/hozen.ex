defmodule JidoFactory.Hozen do
  @moduledoc """
  Hozen's case loop as a `Jido.Blueprint`.

  The stages and the names come from the Hozen source: a GitHub delivery
  starts a repository sync, the case reconciler opens a maintenance case, and
  triage gives the case one next step, or none. A next step is a prompt for a
  coding agent session, or a typed action that the owner approves. The work
  is done at the repository. Then Hozen reads GitHub again, and the refreshed
  evidence proves the case.

  Hozen does not start an agent. It writes the prompt, and a coding agent
  takes it through MCP. Most cases get no next step and stay open.

  Each repository is one source on the floor, and it works as a sensor: it
  reads data outside Jido and emits it into the flow as Signals. An approved
  action is done at the building of its repository. The portfolio has 25
  repositories in five districts.

  The GitHub data here is a fixed mock script. This module calls no GitHub
  API and no model. It is the driver of the Factory.
  """

  alias Jido.Factory

  alias JidoFactory.Hozen.Portfolio

  @repos Portfolio.repos()

  @doc "The districts of the mock portfolio."
  defdelegate districts, to: Portfolio

  @doc "The repositories of the mock portfolio, by source ID."
  def repos, do: @repos

  defmodule Blueprint do
    @moduledoc "The Blueprint of Hozen's maintenance pipeline."
    use Jido.Blueprint, name: "hozen_maintenance"

    alias JidoFactory.Hozen.Stations

    types do
      item(:case, resource: JidoFactory.Stores.HozenCase)
    end

    # One zone for each district, and one source for each repository. A
    # repository is a sensor: it reads GitHub and emits Signals into the flow.
    for district <- JidoFactory.Hozen.Portfolio.districts() do
      zone district.id, name: district.name <> " · repositories" do
        for id <- district.repos do
          source(id,
            name: to_string(id),
            emits: :case,
            signal: "github.delivery",
            connect: Jido.Connect.GitHub
          )
        end
      end
    end

    zone :hozen, name: "Hozen · maintenance" do
      store(:cases, type: :case)

      flow :maintenance, accepts: :case do
        queue(:deliveries,
          name: "Deliveries",
          records: "GitHubEvents.Receipt (refresh)",
          doc:
            "A webhook delivery or a poll result. It does not make a record of its own: it asks for a repository sync."
        )

        station(:sync,
          name: "Repository sync",
          action: Stations.Sync,
          by: :agent,
          operator: "Portfolio.Sync with GitHub.Reader",
          records: "RepositorySync, SyncSection, Change",
          doc:
            "Reads the repository through the bounded reader: issues, pull requests, check runs, workflow runs, and security alerts. One repository at a time."
        )

        station(:reconcile,
          name: "Case reconciler",
          action: Stations.Reconcile,
          by: :agent,
          operator: "Maintenance.CaseReconciler",
          records: "Maintenance.Case (open)",
          doc:
            "Opens or updates one maintenance case for the target: an issue, a pull request, an alert, or the default-branch CI."
        )

        station(:triage,
          name: "Case triage",
          action: Stations.Triage,
          by: :agent,
          operator: "Maintenance.CaseView, fixed rules",
          otherwise: :watching,
          records: "Next step of the Case",
          doc:
            "Gives each case one next step: a prompt for an agent session, a typed action for the owner, or none. Most cases get none and stay open."
        )

        queue(:next_steps,
          name: "Next steps",
          records: "list_item_next_steps (MCP), Daily review",
          doc:
            "The cases with a next step. An agent session reads this list through MCP. The owner sees it as the Daily review."
        )

        gate(:handoff,
          name: "Hand off",
          await: "hozen.next_step.taken",
          then: Stations.Handoff,
          by: :agent,
          outcomes: ["accept", "decline"],
          otherwise: :watching,
          records: "MCPCall, or CaseApproval",
          doc:
            "A coding agent takes the prompt with read_item_next_step. For a typed action, the owner approves. Hozen does not start the agent: the agent pulls."
        )

        station(:bind,
          name: "Source binding",
          action: Stations.Bind,
          by: :agent,
          operator: "The head SHA of the prompt, Maintenance.Authorization",
          records: "Maintenance.Action (running)",
          doc:
            "Confirms that the source is the same as the evidence of the next step. A moved head stops the work."
        )

        gate(:work,
          name: "Work at repository",
          await: "hozen.work.done",
          then: Stations.Work,
          by: :agent,
          operator: "A coding agent session, or Maintenance.Executor",
          outcomes: ["done"],
          records: "A commit or a pull request on GitHub",
          doc:
            "The work is done at the repository. An agent session repairs a pull request, resolves an issue, or updates a dependency. An Operator does a typed action: merge, or rerun failed jobs."
        )

        station(:refresh,
          name: "Evidence refresh",
          action: Stations.Refresh,
          by: :agent,
          operator: "GitHub webhook, Portfolio.Sync",
          records: "RepositorySync",
          doc:
            "Reads GitHub again after the work. A report from an agent changes no case. Only evidence does."
        )

        station(:verify,
          name: "Verify",
          action: Stations.Verify,
          by: :agent,
          operator: "CaseReconciler.prove",
          records: "CaseOutcome (proof)",
          doc: "Proves the result from the refreshed evidence and closes the case."
        )

        sink(:verified,
          name: "Verified",
          records: "Maintenance.Case (verified)",
          doc: "The case is closed with a proof code."
        )

        sink(:watching,
          name: "Open, no next step",
          records: "Maintenance.Case (open)",
          doc:
            "The case has no next step for an agent or the owner. It stays open. In Hozen today this is where most cases are."
        )
      end
    end

    layout do
      for {id, repo} <- JidoFactory.Hozen.Portfolio.repos(), do: place(id, at: repo.at)

      place(:deliveries, at: {14, 9})
      place(:sync, at: {17, 9})
      place(:reconcile, at: {20, 9})
      place(:triage, at: {23, 9})
      place(:next_steps, at: {23, 12})
      place(:handoff, at: {20, 12})
      place(:bind, at: {17, 12})
      place(:work, at: {17, 15})
      place(:refresh, at: {20, 15})
      place(:verify, at: {23, 15})
      place(:verified, at: {26, 15})
      place(:watching, at: {23, 13.8})
      place(:cases, at: {27, 11})
    end
  end

  defmodule Floor do
    @moduledoc "The simulation profile of the Hozen Blueprint: the work time of each step."
    @timing %{
      sync: 2.0,
      reconcile: 1.5,
      triage: 2.0,
      handoff: 3.0,
      bind: 1.5,
      work: 5.0,
      refresh: 2.5,
      verify: 1.5
    }
    def timing, do: @timing
  end

  defmodule Agent do
    @moduledoc "The Factory Agent that runs the Hozen Blueprint."
    use Jido.Factory,
      name: "hozen_factory",
      blueprint: JidoFactory.Hozen.Blueprint,
      driver: JidoFactory.Hozen,
      floor: JidoFactory.Hozen.Floor
  end

  # ---------------------------------------------------------------- lifecycle

  @doc "The ID of the running Hozen Factory Agent, or nil."
  def factory, do: :persistent_term.get({__MODULE__, :factory}, nil)

  @doc "The parts that a player can add to a draft of this floor."
  def catalog do
    [
      %{
        id: "source-check",
        kind: :station,
        name: "Source-state check",
        doc: "Compares the source state with the evidence before the owner decides.",
        step: %{
          kind: :station,
          action: JidoFactory.Hozen.Stations.SourceCheck,
          by: :agent,
          otherwise: :watching
        }
      },
      %{
        id: "security-prompt",
        kind: :station,
        name: "Security fix prompt",
        doc: "Writes a fix prompt for a security case. Put it before Case triage.",
        step: %{kind: :station, action: JidoFactory.Hozen.Stations.SecurityPrompt, by: :agent}
      },
      %{
        id: "notify",
        kind: :station,
        name: "Notify owner",
        doc: "Records a notice for the owner. It sends no message.",
        step: %{kind: :station, action: JidoFactory.Hozen.Stations.Notify, by: :agent}
      },
      %{
        id: "second-approval",
        kind: :gate,
        name: "Second approval",
        doc: "A second person approves the action.",
        step: %{
          kind: :gate,
          await: "hozen.case.second_approval",
          then: JidoFactory.Hozen.Stations.Handoff,
          by: :person,
          otherwise: :watching,
          outcomes: ["accept", "decline"]
        }
      },
      %{
        id: "buffer",
        kind: :queue,
        name: "Buffer",
        doc: "A queue that holds items between two steps.",
        step: %{kind: :queue}
      }
    ]
  end

  def start(runtime \\ []) do
    id = "hozen-#{System.unique_integer([:positive])}"
    {save, runtime} = Keyword.pop(runtime, :save, "hozen")
    runtime = Keyword.merge([pubsub: JidoFactory.PubSub, topic: "factory:" <> id], runtime)

    # A save holds the last published Blueprint. The factory starts from it.
    runtime =
      case save && JidoFactory.Saves.blueprint_json(save) do
        json when is_binary(json) -> Keyword.put(runtime, :blueprint_json, json)
        _ -> runtime
      end

    with {:ok, ^id} <- Factory.start(JidoFactory.Jido, Agent, id: id, runtime: runtime) do
      :persistent_term.put({__MODULE__, :factory}, id)

      JidoFactory.Factories.put(id, %{
        title: "Hozen · repository maintenance",
        about:
          "Hozen's case loop as a Blueprint: triage, hand off to an agent session, work at the repository, and proof from evidence. The GitHub data is a fixed mock script: no GitHub API and no model.",
        demo: false,
        submit: false,
        spawn: {18.0, 5.5},
        fetch_at: "sync",
        enclosed: "hozen",
        agent: Agent,
        save: save,
        stores: %{
          variant: %{case: JidoFactory.Stores.HozenVariant},
          scratch: %{case: JidoFactory.Stores.HozenScratch}
        },
        catalog: catalog(),
        planner: %{
          at: {22.0, 6.6},
          rules: [
            %{
              station: :bind,
              entry: "source-check",
              after: "next_steps",
              at: {21.5, 11.0},
              reason:
                "A WorkStop came at Source binding: the head moved after the next step was written. A check before Hand off keeps that case open and removes the stop."
            },
            %{
              counter: :watching,
              min: 6,
              entry: "security-prompt",
              after: "reconcile",
              at: {21.5, 7.5},
              reason:
                "Six cases have no next step, and most are security findings. A fix prompt before Case triage gives a security case an agent path."
            }
          ]
        },
        agents: [:reviewer, :operator, {:coder, 3}, :fixer],
        repos: Map.new(@repos, fn {id, repo} -> {id, Map.delete(repo, :at)} end)
      })

      {:ok, id}
    end
  end

  # ------------------------------------------------------------------ driver

  # The mock deliveries, in order. The script repeats with new numbers.
  # The mix follows the real Cases list: most cases are security findings and
  # issues with no next step. A few cases get a prompt or a typed action.
  @script [
    %{
      repo: :jido,
      kind: "pull_request",
      author: "dependabot[bot]",
      scope: "patch",
      ci: "passed",
      title: "Bump req from 0.5.8 to 0.5.10"
    },
    %{
      repo: :jido_signal,
      kind: "dependency_vulnerability",
      author: "advisory",
      package: "yaml_elixir",
      advisory: "GHSA-598v-rvxm-fcp8",
      fixed_in: "2.13.0",
      title: "yaml_elixir · GHSA-598v-rvxm-fcp8"
    },
    %{
      repo: :req_llm,
      kind: "pull_request",
      author: "contributor",
      ci: "failed",
      title: "feat: embed with embedContent and accept multimodal inputs"
    },
    %{
      repo: :jido,
      kind: "dependency_vulnerability",
      author: "advisory",
      package: "ash",
      advisory: "GHSA-82c8-2w33-xggc",
      fixed_in: "3.7.2",
      title: "ash · GHSA-82c8-2w33-xggc"
    },
    %{
      repo: :jido_docs,
      kind: "pull_request",
      author: "dependabot[bot]",
      scope: "minor",
      ci: "passed",
      title: "Bump ex_doc from 0.34.0 to 0.35.1"
    },
    %{
      repo: :req_llm,
      kind: "issue",
      author: "maintainer",
      title: "Tracker: catalog roadmap"
    },
    %{
      repo: :jido_signal,
      kind: "pull_request",
      author: "contributor",
      ci: "failed",
      moved: true,
      title: "Add a retry option to the dispatcher"
    },
    %{
      repo: :jido,
      kind: "issue",
      author: "contributor",
      disposition: "decision_required",
      title: "Public API to delete a finished Durable execution"
    },
    %{
      repo: :req_llm,
      kind: "default_branch_ci",
      author: "github-actions",
      ci: "failed",
      ci_after: "failed",
      title: "CI failed on main: test job timed out"
    },
    %{
      repo: :jido_signal,
      kind: "dependency_vulnerability",
      author: "advisory",
      package: "yaml_elixir",
      advisory: "GHSA-598v-rvxm-fcp8",
      fixed_in: "2.13.0",
      title: "yaml_elixir · GHSA-598v-rvxm-fcp8"
    },
    %{
      repo: :jido,
      kind: "issue",
      author: "maintainer",
      title: "Support cross-node access to shared blackboards"
    },
    %{
      repo: :req_llm,
      kind: "pull_request",
      author: "contributor",
      ci: "passed",
      title: "Use a shared catalog in Hex and npm"
    }
  ]

  @doc "The mock script of deliveries."
  def script, do: @script

  def sources(%{t: t, counts: counts}, memo) do
    memo = Map.merge(%{next_at: 1.0, n: 0}, memo)

    if t >= memo.next_at and Map.get(counts, :deliveries, 0) < 5 do
      event = Enum.at(@script, rem(memo.n, length(@script)))

      # The first pass uses the repositories of the script. A later pass moves each event to another repository.
      source =
        if memo.n < length(@script),
          do: event.repo,
          else: Enum.at(Enum.sort(Map.keys(@repos)), rem(memo.n * 7, map_size(@repos)))

      repo = @repos[source]
      number = 400 + memo.n * 3 + 1

      data =
        event
        |> Map.drop([:title])
        |> Map.merge(%{
          repo: repo.name,
          repository: repo.full,
          mode: repo.mode,
          source: to_string(source),
          number: number,
          sha: Factory.sha({event.title, memo.n}),
          state: "Delivery received"
        })

      {[%{source: source, item: %{title: event.title, data: data}}],
       %{memo | next_at: t + 4.0, n: memo.n + 1}}
    else
      {[], memo}
    end
  end

  def decorate(%{type: :case, data: data} = item, n),
    do: %{item | id: "HZ-#{n}", label: "#{data[:repo]}##{data[:number]}"}

  def decorate(item, _n), do: item

  def decide(%{id: :work}, _item), do: %{decision: "done"}
  def decide(_step, _item), do: %{decision: "accept"}
end
