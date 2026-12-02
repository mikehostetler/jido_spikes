defmodule JidoFactory.BeamWeaver.Stations do
  @moduledoc """
  The stations of the BeamWeaver flow. Each is a `Jido.Action` that runs real
  `git` commands. The names follow `BeamWeaver.Flows.EditorActions`.
  """

  alias JidoFactory.BeamWeaver.Git

  @doc false
  def halt(reason),
    do: %{
      auto: false,
      scope: "Run",
      reason: reason,
      owner: "Maintainer",
      release: "a person corrects the cause or discards the order"
    }

  @doc false
  def error({command, code, output}), do: "git #{command} failed with status #{code}: #{output}"
  def error(other), do: inspect(other)

  defmodule OpenCheckout do
    use JidoFactory.Station,
      name: "open_work_order_checkout",
      id: "beam_weaver/open-checkout",
      description: "Adds a detached Git worktree for the run at the clean base revision."

    alias JidoFactory.BeamWeaver.{Git, Stations}

    @impl true
    def run(%{item: item}, _context) do
      repository = item.data.repository
      checkout = Path.join([Path.dirname(repository), "checkouts", item.id])
      if File.dir?(checkout), do: Git.run(repository, ["worktree", "remove", "--force", checkout])

      with {:ok, ""} <- Git.run(repository, ["status", "--porcelain"]),
           {:ok, base} <- Git.head(repository),
           {:ok, _} <- Git.run(repository, ["worktree", "add", "-q", "--detach", checkout, base]) do
        {:ok,
         %{
           item:
             put_data(item, %{
               run: "RUN-" <> item.id,
               base: base,
               checkout: checkout,
               state: "Checkout open"
             }),
           events: ["Checkout opened at base #{Git.short(base)}: git worktree add --detach"]
         }}
      else
        {:ok, dirty} when is_binary(dirty) ->
          {:ok, %{stop: Stations.halt("The repository has uncommitted changes")}}

        {:error, reason} ->
          {:ok, %{stop: Stations.halt(Stations.error(reason))}}
      end
    end
  end

  defmodule Plan do
    use JidoFactory.Station,
      name: "local_harness_plan",
      id: "beam_weaver/harness-plan",
      description: "Harness step, role plan. A fixed local plan, with no model."

    @impl true
    def run(%{item: item}, _context) do
      plan = [
        "Write #{item.data.path} in the checkout.",
        "Stage the change and run git diff --check.",
        "Commit the candidate for review."
      ]

      {:ok,
       %{
         item: put_data(item, %{plan: plan, harness_steps: ["plan"]}),
         events: ["Local harness (plan): #{length(plan)} steps for #{item.data.path}"]
       }}
    end
  end

  defmodule Implement do
    use JidoFactory.Station,
      name: "local_harness_implement",
      id: "beam_weaver/harness-implement",
      description:
        "Harness step, role implement. Writes the file that the order names into the checkout."

    alias JidoFactory.BeamWeaver.Stations

    @impl true
    def run(%{item: item}, _context) do
      checkout = item.data.checkout
      path = to_string(item.data[:path] || "")
      target = Path.expand(path, checkout)

      cond do
        path == "" or Path.type(path) != :relative or
          not String.starts_with?(target, checkout <> "/") or String.starts_with?(path, ".git") ->
          {:ok,
           %{stop: Stations.halt("The path #{inspect(path)} is not a file inside the checkout")}}

        true ->
          File.mkdir_p!(Path.dirname(target))
          File.write!(target, item.data[:text] || "")
          steps = (item.data[:harness_steps] || []) ++ ["implement"]

          {:ok,
           %{
             item: put_data(item, %{harness_steps: steps, state: "Candidate written"}),
             events: [
               "Local harness (implement): wrote #{path} (#{byte_size(item.data[:text] || "")} bytes)"
             ]
           }}
      end
    end
  end

  defmodule Check do
    use JidoFactory.Station,
      name: "check_work_order_checkout",
      id: "beam_weaver/check-checkout",
      description: "Stages the change, runs git diff --check, and commits the candidate."

    alias JidoFactory.BeamWeaver.{Git, Stations}

    @impl true
    def run(%{item: item}, _context) do
      checkout = item.data.checkout
      base = item.data.base

      with {:ok, ^base} <- Git.head(checkout),
           {:ok, _} <- Git.run(checkout, ["add", "-A"]),
           {:ok, _} <- Git.run(checkout, ["diff", "--cached", "--check"]),
           {:ok, stat} when stat != "" <- Git.run(checkout, ["diff", "--cached", "--stat"]),
           {:ok, tree} <- Git.run(checkout, ["write-tree"]),
           {:ok, _} <-
             Git.run(checkout, ["commit", "-q", "-m", "#{item.title}\n\nWork order: #{item.id}"]),
           {:ok, commit} <- Git.head(checkout),
           {:ok, patch} <- Git.run(checkout, ["diff", "--no-ext-diff", base, commit]) do
        data = %{
          candidate: commit,
          tree: tree,
          stat: stat |> String.split("\n") |> List.last() |> String.trim(),
          patch: String.slice(patch, 0, 4000),
          state: "Candidate waits for review"
        }

        {:ok,
         %{
           item: put_data(item, data),
           events: [
             good("Check: git diff --check passed"),
             "Candidate commit #{Git.short(commit)}: #{data.stat}"
           ]
         }}
      else
        {:ok, ""} ->
          {:ok, %{stop: Stations.halt("The candidate has no changes")}}

        {:ok, other} ->
          {:ok,
           %{
             stop:
               Stations.halt("The checkout is at #{Git.short(other)}, not at the base revision")
           }}

        {:error, reason} ->
          {:ok, %{stop: Stations.halt(Stations.error(reason))}}
      end
    end
  end

  defmodule Review do
    use JidoFactory.Station,
      name: "record_review_decision",
      id: "beam_weaver/review",
      description: "Records the review decision. A reject ends the run with no delivery."

    alias JidoFactory.BeamWeaver.Git

    @impl true
    def run(%{item: item, decision: "approve"}, _context) do
      {:ok,
       %{
         item: put_data(item, %{decision: "approve", state: "Approved"}),
         events: [good("Review: approve candidate #{Git.short(item.data.candidate)}")]
       }}
    end

    def run(%{item: item, decision: decision}, _context) do
      Git.run(item.data.repository, ["worktree", "remove", "--force", item.data.checkout])

      {:ok,
       %{
         item: put_data(item, %{decision: decision, state: "Rejected. Nothing was delivered."}),
         events: [
           bad(
             "Review: reject candidate #{Git.short(item.data.candidate)}. The checkout is removed."
           )
         ],
         route: :otherwise
       }}
    end
  end

  defmodule Deliver do
    use JidoFactory.Station,
      name: "deliver_work_order_checkout",
      id: "beam_weaver/deliver-checkout",
      description: "Merges the approved candidate into the branch with --ff-only."

    alias JidoFactory.BeamWeaver.{Git, Stations}

    @impl true
    def run(%{item: item}, _context) do
      %{repository: repository, base: base, candidate: commit, checkout: checkout} = item.data

      with {:ok, ^base} <- Git.head(repository),
           {:ok, _} <- Git.run(repository, ["merge", "-q", "--ff-only", commit]),
           {:ok, ^commit} <- Git.head(repository) do
        Git.run(repository, ["worktree", "remove", "--force", checkout])
        receipt = "#{item.id}/project/merge/#{Git.short(commit)}"

        {:ok,
         %{
           item: put_data(item, %{receipt: receipt, state: "Delivered"}),
           events: [
             good(
               "Delivered: git merge --ff-only #{Git.short(commit)} on project@main. Receipt #{receipt}"
             )
           ],
           effects: [
             %{
               kind: :commit,
               repo: "project",
               sha: Git.short(commit),
               label: item.label,
               msg: item.title,
               item_id: item.id,
               state: "verified"
             }
           ]
         }}
      else
        {:ok, head} ->
          {:ok,
           %{
             stop:
               Stations.halt(
                 "The branch is at #{Git.short(head)}, not at the expected base #{Git.short(base)}"
               )
           }}

        {:error, reason} ->
          {:ok, %{stop: Stations.halt(Stations.error(reason))}}
      end
    end
  end
end
