defmodule JidoFactory.Station do
  @moduledoc "A station Action of the demo. Each one is a `Jido.Action` with the Factory's Action contract."

  defmacro __using__(opts) do
    quote do
      use Jido.Action,
        name: unquote(opts[:name]),
        description: unquote(opts[:description]),
        id: unquote(opts[:id] || "jido_factory/" <> to_string(opts[:name])),
        vsn: unquote(opts[:vsn] || 1),
        schema:
          Jido.Joi.object(%{
            item: Jido.Joi.map(),
            attempt: Jido.Joi.integer() |> Jido.Joi.optional(),
            decision: Jido.Joi.string() |> Jido.Joi.optional()
          }),
        output_schema: Jido.Joi.map()

      import JidoFactory.Station, only: [good: 1, bad: 1, put_data: 2, linked: 3]
    end
  end

  def good(text), do: %{text: text, kind: :good}
  def bad(text), do: %{text: text, kind: :bad}
  def put_data(item, changes), do: %{data: Map.merge(item.data, changes)}

  @doc """
  Record effects for the plan ticket or the maintenance case that an order
  came from. The Action reads the stored record and returns its new value.
  """
  def linked(%{data: %{plan_id: plan_id, ticket_id: ticket_id}}, ticket_state, _case_state)
      when is_binary(plan_id) do
    case JidoFactory.Stores.fetch(JidoFactory.Stores.Plan, plan_id) do
      nil ->
        []

      plan ->
        tickets =
          Enum.map(
            plan.data.tickets,
            &if(&1.id == ticket_id, do: %{&1 | state: ticket_state}, else: &1)
          )

        done = Enum.count(tickets, &(&1.state == "Accepted"))

        state =
          cond do
            done == length(tickets) -> "Complete. All tickets accepted."
            done > 0 -> "#{done} of #{length(tickets)} tickets accepted"
            true -> plan.state
          end

        event =
          if ticket_state == "Accepted",
            do: %{
              event: "#{plan_id}: #{state}",
              event_kind: if(done == length(tickets), do: :good, else: :info)
            },
            else: %{}

        [
          Map.merge(
            %{
              kind: :record,
              type: :plan,
              id: plan_id,
              title: plan.title,
              state: state,
              data: %{plan.data | tickets: tickets, state: state}
            },
            event
          )
        ]
    end
  end

  def linked(%{data: %{case_id: case_id}}, _ticket_state, case_state)
      when is_binary(case_id) and is_binary(case_state) do
    case JidoFactory.Stores.fetch(JidoFactory.Stores.Case, case_id) do
      nil ->
        []

      record ->
        [
          %{
            kind: :record,
            type: :case,
            id: case_id,
            title: record.title,
            state: case_state,
            data: Map.put(record.data, :state, case_state)
          }
        ]
    end
  end

  def linked(_item, _ticket_state, _case_state), do: []
end

defmodule JidoFactory.Stations do
  @moduledoc """
  The mock stations of the demo. Each module is a real `Jido.Action` that the
  Factory runs through `Jido.Exec`. The work is fixed mock logic. No station
  calls a model, GitHub, or Git.
  """

  alias JidoFactory.Demo

  defmodule Workshop do
    use JidoFactory.Station,
      name: "factory_workshop",
      description: "Changes one idea into a draft plan."

    @impl true
    def run(%{item: item}, _context) do
      idea = Demo.idea(item.data.idea)
      n = item.data.n

      tickets =
        idea.tickets
        |> Enum.with_index(1)
        |> Enum.map(fn {t, i} ->
          %{id: "P#{n}.#{i}", title: t.title, two: t[:two] == true, state: "Draft"}
        end)

      data =
        Map.merge(item.data, %{
          epic: idea.epic,
          tickets: tickets,
          state: "Draft plan. Waits for approval."
        })

      {:ok,
       %{
         item: %{type: :plan, title: idea.epic, data: data},
         events: [
           "PlanStepRun complete: draft plan \"#{idea.epic}\" with #{length(tickets)} tickets"
         ]
       }}
    end
  end

  defmodule PublishTickets do
    use JidoFactory.Station,
      name: "factory_publish_tickets",
      description: "Publishes each ticket of an approved plan as one work order."

    @impl true
    def run(%{item: item}, _context) do
      n = item.data.n
      state = "Approved. Tickets are in the factory."
      tickets = Enum.map(item.data.tickets, &%{&1 | state: "Queued"})

      orders =
        tickets
        |> Enum.with_index()
        |> Enum.map(fn {ticket, i} ->
          repos =
            if ticket.two,
              do: ["jido", "jido_signal"],
              else: [if(rem(n + i, 2) == 1, do: "jido", else: "jido_signal")]

          %{
            flow: :line,
            type: :order,
            label: ticket.id,
            title: ticket.title,
            delay: i * 0.45,
            data: %{
              src: "plan",
              origin: "PlanItem #{ticket.id} at PlanRevision 1 of #{item.id}",
              plan_id: item.id,
              ticket_id: ticket.id,
              targets: Enum.map(repos, &%{repo: &1, ref: "main", state: "pending"}),
              cand: 0,
              flags: %{}
            }
          }
        end)

      {:ok,
       %{
         events: [
           good("PlanRevision 1 approved. #{length(tickets)} tickets published to the backlog.")
         ],
         effects: [
           %{
             kind: :record,
             type: :plan,
             id: item.id,
             title: item.title,
             state: state,
             data: Map.merge(item.data, %{rev: 1, tickets: tickets, state: state})
           }
         ],
         spawn: orders,
         consume: true
       }}
    end
  end

  defmodule Collect do
    use JidoFactory.Station,
      name: "factory_collect",
      description: "Records evidence for a signal and groups related signals into one case."

    @impl true
    def run(%{item: item}, context) do
      sig = %{id: item.id, text: item.data.text}

      open =
        item.data.sig_type == "dep" &&
          Enum.find(
            context.items,
            &(&1.type == :case and &1.data.sig_type == "dep" and &1.data.repo == item.data.repo and
                &1.phase != :done)
          )

      if open do
        {:ok,
         %{
           merge_into: %{
             id: open.id,
             data: Map.update!(open.data, :signals, &(&1 ++ [sig])),
             event: "Signal #{item.id} added to this case: #{item.data.text}"
           }
         }}
      else
        evidence = "EvidenceCollection at #{item.data.repo}@#{context.heads[item.data.repo]}"

        data =
          Map.merge(item.data, %{
            title: item.data.order,
            signals: [sig],
            state: "Open. Waits for triage.",
            evidence: evidence
          })

        {:ok,
         %{
           item: %{type: :case, title: item.data.order, data: data},
           events: ["MaintenanceCase opened from #{item.id}. #{evidence}"]
         }}
      end
    end
  end

  defmodule Triage do
    use JidoFactory.Station,
      name: "factory_triage",
      description: "Applies the triage decision to a case."

    @impl true
    def run(%{item: item, decision: "order"}, _context) do
      state = "Repair order queued"

      order = %{
        flow: :line,
        type: :order,
        label: item.label,
        title: "#{item.data.title} in #{item.data.repo}",
        data: %{
          src: "case",
          origin: "MaintenanceCase #{item.id} with its evidence",
          case_id: item.id,
          targets: [%{repo: item.data.repo, ref: "main", state: "pending"}],
          cand: 0,
          flags: %{}
        }
      }

      {:ok,
       %{
         events: [good("Triage: make a repair order")],
         effects: [
           %{
             kind: :record,
             type: :case,
             id: item.id,
             title: item.title,
             state: state,
             data: Map.put(item.data, :state, state)
           }
         ],
         spawn: [order],
         consume: true
       }}
    end

    def run(%{item: item, decision: decision}, _context) do
      {state, text} =
        if decision == "defer",
          do:
            {"Deferred at triage. No order.",
             "Triage: defer the case. It stays below the maintenance policy threshold."},
          else:
            {"Closed at triage. No order.",
             "Triage: close the case. No repository change is necessary."}

      {:ok, %{item: put_data(item, %{state: state}), events: [text], route: :otherwise}}
    end
  end

  defmodule Prepare do
    use JidoFactory.Station,
      name: "factory_prepare",
      description: "Starts the Run and records the base revision of each target."

    @impl true
    def run(%{item: item}, context) do
      bases = Enum.map_join(item.data.targets, ", ", &"#{&1.repo}@#{context.heads[&1.repo]}")
      run = "RUN-#{item.data.n}-1"

      {:ok,
       %{
         item: put_data(item, %{run: run, cand: 1}),
         events: ["Run #{run} started. RunTarget: base revision recorded for #{bases}"],
         effects: linked(item, "In work", "Repair order in work")
       }}
    end
  end

  defmodule Design do
    use JidoFactory.Station, name: "factory_design", description: "Records the approach."
    @impl true
    def run(%{item: _item}, _context), do: {:ok, %{events: ["Artifact: approach recorded"]}}
  end

  defmodule Implement do
    use JidoFactory.Station, name: "factory_implement", description: "Produces a candidate."

    @impl true
    def run(%{item: %{data: %{flags: %{andon: true} = flags}} = item}, _context)
        when not is_map_key(flags, :andon_done) do
      {:ok,
       %{
         item: put_data(item, %{flags: Map.put(flags, :andon_done, true)}),
         stop: %{
           scope: "Run",
           reason: "Checks fail on the base revision",
           owner: "Maintainer",
           release: "the base revision passes its checks"
         }
       }}
    end

    def run(%{item: item}, _context),
      do: {:ok, %{events: ["Artifact: candidate #{item.data.cand} produced"]}}
  end

  defmodule Check do
    use JidoFactory.Station,
      name: "factory_check",
      description: "Records check evidence for the candidate."

    @impl true
    def run(%{item: item}, _context),
      do: {:ok, %{events: ["Artifact: check evidence recorded for candidate #{item.data.cand}"]}}
  end

  defmodule Audit do
    use JidoFactory.Station,
      name: "factory_audit",
      description: "Records audit evidence. Added in revision 4."

    @impl true
    def run(%{item: _item}, _context),
      do:
        {:ok,
         %{events: [%{text: "Artifact: audit evidence recorded (revision 4 step)", kind: :rev}]}}
  end

  defmodule Review do
    use JidoFactory.Station,
      name: "factory_review",
      description: "Records the review decision for one candidate."

    @impl true
    def run(%{item: item, decision: "reject"}, _context) do
      data = %{cand: item.data.cand + 1, flags: Map.put(item.data.flags, :reject_done, true)}

      {:ok,
       %{
         item: put_data(item, data),
         events: [bad("WorkReview: reject candidate #{item.data.cand}. Rework starts.")]
       }}
    end

    def run(%{item: item}, _context) do
      again = if item.data.cand > 1, do: " (new decision for the changed candidate)", else: ""
      {:ok, %{events: [good("WorkReview: approve candidate #{item.data.cand}#{again}")]}}
    end
  end

  defmodule Deliver do
    use JidoFactory.Station,
      name: "factory_deliver",
      description: "Writes one commit to each target branch."

    @impl true
    def run(%{item: item}, _context) do
      flags = item.data.flags
      targets = item.data.targets

      split? =
        length(targets) == 2 and flags[:split] == true and not is_map_key(flags, :split_done)

      {targets, effects, events} =
        targets
        |> Enum.with_index()
        |> Enum.reduce({[], [], []}, fn {target, i}, {targets, effects, events} ->
          cond do
            target.state not in ["pending", "stopped"] ->
              {targets ++ [target], effects, events}

            split? and i == 1 ->
              {targets ++ [%{target | state: "stopped"}], effects, events}

            true ->
              sha = Jido.Factory.sha({item.id, target.repo})
              receipt = "#{item.id}/#{target.repo}/commit"

              commit = %{
                kind: :commit,
                repo: target.repo,
                sha: sha,
                label: item.label,
                msg: item.title,
                item_id: item.id
              }

              event =
                good(
                  "DeliveryReceipt: commit #{sha} on #{target.repo}@#{target.ref}. Effect key #{receipt}"
                )

              {targets ++ [Map.merge(target, %{state: "delivered", sha: sha, receipt: receipt})],
               effects ++ [commit], events ++ [event]}
          end
        end)

      if split? do
        repo = Enum.at(targets, 1).repo
        outside = Jido.Factory.sha({item.id, repo, :outside})

        {:ok,
         %{
           item: put_data(item, %{targets: targets, flags: Map.put(flags, :split_done, true)}),
           events: events,
           effects:
             effects ++
               [
                 %{
                   kind: :commit,
                   repo: repo,
                   sha: outside,
                   outside: true,
                   state: "outside",
                   msg: "Commit from outside the factory"
                 }
               ],
           stop: %{
             scope: "RunTarget #{repo}",
             reason: "The branch is at #{outside}, not at the expected base revision",
             owner: "Maintainer",
             release: "the candidate is reconciled with the current branch"
           }
         }}
      else
        {:ok, %{item: put_data(item, %{targets: targets}), events: events, effects: effects}}
      end
    end
  end

  defmodule Verify do
    use JidoFactory.Station,
      name: "factory_verify",
      description: "Confirms each commit with fresh evidence from the branch."

    @impl true
    def run(%{item: item}, _context) do
      shas = Enum.map(item.data.targets, & &1.sha)
      targets = Enum.map(item.data.targets, &%{&1 | state: "verified"})
      closed = linked(item, nil, "Closed. Verified by fresh evidence.")

      events =
        [good("Verification: fresh evidence from the branch confirms #{Enum.join(shas, ", ")}")] ++
          if(closed == [],
            do: [],
            else: [good("MaintenanceCase #{item.data[:case_id]} closed by Verification")]
          )

      {:ok,
       %{
         item: put_data(item, %{targets: targets}),
         events: events,
         effects: [%{kind: :commit_state, shas: shas, state: "verified"} | closed]
       }}
    end
  end

  defmodule Accept do
    use JidoFactory.Station,
      name: "factory_accept",
      description: "Records the acceptance decision."

    @impl true
    def run(%{item: item}, _context) do
      shas = Enum.map(item.data.targets, & &1.sha)

      {:ok,
       %{
         item: put_data(item, %{state: "Accepted"}),
         events: [good("WorkAcceptance: the acceptor accepts the result")],
         effects: [
           %{kind: :commit_state, shas: shas, state: "accepted"} | linked(item, "Accepted", nil)
         ]
       }}
    end
  end
end
