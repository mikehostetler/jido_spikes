defmodule JidoFactory.Hozen.Stations do
  @moduledoc """
  The station Actions of the Hozen Blueprint. Each one is a `Jido.Action`.

  The Actions use the names and the rules of the Hozen source. They read the
  mock data of the item and call no GitHub API.
  """

  @dependabot ["dependabot[bot]", "dependabot", "app/dependabot"]

  def dependabot?(%{author: author}), do: author in @dependabot
  def dependabot?(_data), do: false

  @doc "The target key of a case, as in `Maintenance.Case.target_key`."
  def target_key(%{kind: "issue", number: n}), do: "issue:#{n}"
  def target_key(%{kind: "pull_request", number: n}), do: "pr:#{n}"
  def target_key(%{kind: "dependabot_alert", number: n}), do: "alert:#{n}"
  def target_key(%{kind: "default_branch_ci"}), do: "branch:main"
  def target_key(%{kind: "dependency_vulnerability"} = data), do: "advisory:#{data[:advisory]}"

  defmodule Sync do
    use JidoFactory.Station,
      name: "hozen_repository_sync",
      id: "hozen/repository-sync",
      description: "Reads one repository through the bounded reader. Mock data."

    @impl true
    def run(%{item: item}, _context) do
      {:ok,
       %{
         item: put_data(item, %{sync: "complete", state: "Synced at #{item.data.sha}"}),
         events: [
           "RepositorySync complete for #{item.data.repository}: metadata, issues, pull_requests, workflow_runs, security"
         ]
       }}
    end
  end

  defmodule Reconcile do
    use JidoFactory.Station,
      name: "hozen_case_reconciler",
      id: "hozen/case-reconciler",
      description: "Opens one maintenance case for the target."

    alias JidoFactory.Hozen.Stations

    @impl true
    def run(%{item: item}, _context) do
      key = Stations.target_key(item.data)

      {:ok,
       %{
         item:
           put_data(item, %{
             case_state: "open",
             target_key: key,
             evidence_basis: item.data.sha,
             state: "Case open"
           }),
         events: ["Case opened: kind #{item.data.kind}, target #{key}"]
       }}
    end
  end

  defmodule Triage do
    use JidoFactory.Station,
      name: "hozen_case_triage",
      id: "hozen/case-triage",
      description: "Fixed rules give each case one next step, or none. No model."

    alias JidoFactory.Hozen.Stations

    @impl true
    def run(%{item: item}, _context) do
      case next_step(item.data) do
        {:prompt, operation, reason} ->
          {:ok,
           %{
             item:
               put_data(item, %{
                 next_step: "agent_prompt",
                 handoff: "agent_session",
                 operation: operation,
                 state: "Prompt ready: #{operation}"
               }),
             events: [good("Next step: agent prompt (#{operation}). #{reason}")]
           }}

        {:approval, operation, rule} ->
          {:ok,
           %{
             item:
               put_data(item, %{
                 next_step: "approval",
                 handoff: "owner",
                 operation: operation,
                 rule: rule,
                 state: "Ready to run: #{operation}"
               }),
             events: [good("#{rule} recommends #{operation}. It waits for the owner.")]
           }}

        {:none, code, reason} ->
          {:ok,
           %{
             item: put_data(item, %{next_step: code, state: "Open. #{reason}"}),
             events: ["Triage: #{code}. #{reason}"],
             route: :otherwise
           }}
      end
    end

    @doc """
    The next step of a case: a prompt for an agent session, a typed action
    that the owner approves, or none.
    """
    def next_step(%{mode: "monitored"}),
      do: {:none, "monitored", "The repository is monitored, so Hozen gives no next step."}

    # Hozen has no prompt for a security case. A draft can add one with the Security fix prompt station.
    def next_step(%{kind: "dependency_vulnerability", security_prompt: true}),
      do: {:prompt, "agent.fix_dependency", "A dependency matches a published advisory."}

    def next_step(%{kind: "dependency_vulnerability"}),
      do:
        {:none, "review_security_finding",
         "A dependency matches a published advisory. No agent path."}

    def next_step(%{kind: "issue", disposition: "decision_required"}),
      do: {:prompt, "agent.resolve_issue", "This issue needs a maintainer decision."}

    def next_step(%{kind: "issue"}),
      do: {:none, "within_policy", "This issue is within the current review policy."}

    def next_step(%{kind: "pull_request", ci: "failed"}),
      do: {:prompt, "agent.repair_pull_request", "A check failed on the current PR head."}

    def next_step(%{kind: "pull_request"} = data) do
      if Stations.dependabot?(data) and data[:ci] == "passed" and
           data[:scope] in ["patch", "minor"],
         do: {:approval, "pull_request.merge", "DependabotGreenCI"},
         else: {:none, "no_recommendation", "Hozen has no merge recommendation."}
    end

    def next_step(%{kind: "default_branch_ci", ci: "failed"}),
      do: {:approval, "workflow_run.rerun_failed_jobs", "FailedDefaultBranchCI"}

    def next_step(_data),
      do: {:none, "no_recommendation", "No rule gives a next step for this case."}
  end

  defmodule Handoff do
    use JidoFactory.Station,
      name: "hozen_handoff",
      id: "hozen/handoff",
      description: "An agent session takes the prompt, or the owner approves the typed action."

    @impl true
    def run(%{item: %{data: %{handoff: "agent_session"}} = item, decision: "accept"}, _context) do
      {:ok,
       %{
         item:
           put_data(item, %{action_state: "taken", state: "Prompt taken by an agent session"}),
         events: [good("MCP read_item_next_step: an agent session took #{item.data.operation}")]
       }}
    end

    def run(%{item: item, decision: "accept"}, _context) do
      {:ok,
       %{
         item: put_data(item, %{action_state: "queued", state: "Approved. Action queued"}),
         events: [good("Approved: #{item.data.operation}. Action queued")]
       }}
    end

    def run(%{item: item}, _context) do
      {:ok,
       %{
         item: put_data(item, %{state: "Open. The next step was declined."}),
         events: ["Declined: #{item.data.operation}"],
         route: :otherwise
       }}
    end
  end

  defmodule Bind do
    use JidoFactory.Station,
      name: "hozen_source_binding",
      id: "hozen/source-binding",
      description: "Confirms that the source is the same as the evidence of the next step."

    @impl true
    # The head moved after the next step was written: the prompt or approval is bound to an old SHA.
    def run(%{item: %{data: %{moved: true} = data} = item}, _context)
        when not is_map_key(data, :refreshed) do
      {:ok,
       %{
         item: put_data(item, %{refreshed: true, action_state: "blocked"}),
         stop: %{
           auto: false,
           scope: "Action",
           reason: "The source changed after the next step: the head SHA is not the bound SHA",
           owner: "Maintainer",
           release: "the evidence is refreshed and the next step is bound to the new head"
         }
       }}
    end

    def run(%{item: item}, _context) do
      {:ok,
       %{
         # `at` names the place of the work: the building of the repository.
         item:
           put_data(item, %{
             action_state: "running",
             at: item.data.source,
             state: "Bound to #{item.data.sha}. Work goes to #{item.data.repo}"
           }),
         events: ["Source is current: head #{item.data.sha}, #{item.data.repo} is maintained"]
       }}
    end
  end

  defmodule Work do
    use JidoFactory.Station,
      name: "hozen_work_at_repository",
      id: "hozen/work-at-repository",
      description:
        "The work at the repository: an agent session, or one typed action. Mock, with no GitHub API."

    @impl true
    def run(%{item: item}, _context) do
      text = result(item.data)

      {:ok,
       %{
         item:
           put_data(item, %{at: nil, action_state: "checking", ci_state: "pending", state: text}),
         events: [good(text)]
       }}
    end

    defp result(%{operation: "agent.repair_pull_request"} = data),
      do: "Agent session pushed a fix to #{data.repo}##{data.number}: a new head commit"

    defp result(%{operation: "agent.resolve_issue"} = data),
      do: "Agent session opened a pull request with Fixes ##{data.number} in #{data.repo}"

    defp result(%{operation: "agent.fix_dependency"} = data),
      do:
        "Agent session opened a pull request in #{data.repo}: #{data[:package]} to #{data[:fixed_in]}"

    defp result(%{operation: "pull_request.merge"} = data),
      do: "github.pull_request.merge: #{data.repo}##{data.number} merged (squash) at #{data.sha}"

    defp result(%{operation: "workflow_run.rerun_failed_jobs"} = data),
      do:
        "github.workflow_run.rerun: failed jobs of #{data.repo} run #{data.number} started again"
  end

  defmodule Refresh do
    use JidoFactory.Station,
      name: "hozen_evidence_refresh",
      id: "hozen/evidence-refresh",
      description: "Reads GitHub again after the work. Hozen believes evidence, not a report."

    @impl true
    def run(%{item: %{data: %{ci_after: "failed"} = data} = item}, _context)
        when not is_map_key(data, :ci_fixed) do
      {:ok,
       %{
         item: put_data(item, %{ci_fixed: true, ci_state: "failed"}),
         stop: %{
           auto: false,
           scope: "Repository #{data.repo}",
           reason: "The checks failed on GitHub after the work",
           owner: "Maintainer",
           release: "the failed checks pass on the current head"
         }
       }}
    end

    def run(%{item: item}, _context) do
      {:ok,
       %{
         item: put_data(item, %{ci_state: "passed", action_state: "succeeded"}),
         events: ["GitHub webhook: evidence of #{item.data.repository} refreshed. Checks passed"]
       }}
    end
  end

  defmodule Verify do
    use JidoFactory.Station,
      name: "hozen_case_proof",
      id: "hozen/case-proof",
      description: "Proves the result from refreshed evidence and closes the case."

    @proof %{
      "pull_request.merge" => "pr_merged",
      "workflow_run.rerun_failed_jobs" => "ci_passed",
      "agent.repair_pull_request" => "checks_passed",
      "agent.resolve_issue" => "issue_fixed_by_pull_request",
      "agent.fix_dependency" => "dependency_fixed"
    }

    @impl true
    def run(%{item: item}, _context) do
      proof = @proof[item.data.operation]

      {:ok,
       %{
         item:
           put_data(item, %{case_state: "verified", proof: proof, state: "Verified: #{proof}"}),
         events: [good("Case verified from refreshed evidence. Proof: #{proof}")]
       }}
    end
  end

  # ------------------------------------------------- catalog for the draft

  defmodule SourceCheck do
    use JidoFactory.Station,
      name: "hozen_source_state_check",
      id: "hozen/source-state-check",
      description: "Compares the source state with the evidence before the owner decides."

    @impl true
    def run(%{item: %{data: %{moved: true}} = item}, _context) do
      {:ok,
       %{
         item: put_data(item, %{source_check: "moved", state: "Source moved: evidence is stale"}),
         events: ["Source-state check: the head moved after the sync. The case stays open."],
         route: :otherwise
       }}
    end

    def run(%{item: item}, _context) do
      {:ok,
       %{
         item: put_data(item, %{source_check: "current"}),
         events: ["Source-state check: the evidence is current"]
       }}
    end
  end

  defmodule Notify do
    use JidoFactory.Station,
      name: "hozen_notify_owner",
      id: "hozen/notify-owner",
      description: "Records a notice for the owner. Mock: it sends no message."

    @impl true
    def run(%{item: item}, _context) do
      {:ok,
       %{
         item: put_data(item, %{notified: true}),
         events: ["Owner notice recorded for #{item.data.repository}"]
       }}
    end
  end

  defmodule SecurityPrompt do
    use JidoFactory.Station,
      name: "hozen_security_fix_prompt",
      id: "hozen/security-fix-prompt",
      description: "Writes a fix prompt for a security case. Put it before Case triage."

    @impl true
    def run(
          %{item: %{data: %{kind: "dependency_vulnerability", mode: "maintained"}} = item},
          _context
        ) do
      {:ok,
       %{
         item: put_data(item, %{security_prompt: true}),
         events: [
           "Fix prompt written: update #{item.data[:package]} to #{item.data[:fixed_in]} in #{item.data.repo}"
         ]
       }}
    end

    def run(%{item: item}, _context), do: {:ok, %{item: item}}
  end
end
