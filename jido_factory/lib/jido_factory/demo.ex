defmodule JidoFactory.Demo do
  @moduledoc """
  The driver of the demo Factory: mock sources, mock people, and item names.

  This module is the world outside the Blueprint. A real system replaces it
  with GitHub observations, a planning workshop, and decisions from people.
  """

  alias Jido.Factory

  @ideas [
    %{
      text: "Make webhook delivery reliable",
      epic: "Reliable webhook delivery",
      tickets: [
        %{title: "Add a retry to the webhook client"},
        %{title: "Record each delivery attempt"},
        %{title: "Align the retry schema in two repositories", two: true}
      ]
    },
    %{
      text: "\"Can we cut the CI time in half?\"",
      epic: "Faster CI",
      tickets: [%{title: "Repair the CI cache key"}, %{title: "Divide the slow test group"}]
    },
    %{
      text: "Support the next Elixir release",
      epic: "Elixir upgrade",
      tickets: [
        %{title: "Raise the minimum Elixir version"},
        %{title: "Remove the deprecated callback"},
        %{title: "Update the release document"}
      ]
    }
  ]

  @signals [
    %{
      type: "issue",
      text: "Issue: signal test fails at random",
      order: "Repair the signal test that fails at random"
    },
    %{type: "dep", text: "req 0.5.2 → 0.5.4", order: "Update dependencies", pair: true},
    %{type: "dep", text: "telemetry 1.2 → 1.3", order: "Update dependencies"},
    %{
      type: "sec",
      text: "Advisory for a transitive dependency (mock)",
      order: "Apply the security advisory"
    },
    %{
      type: "issue",
      text: "Issue: question about configuration",
      order: "Answer the configuration question"
    },
    %{type: "dep", text: "jason 1.4.1 → 1.4.4", order: "Update dependencies", pair: true},
    %{type: "dep", text: "plug 1.16 → 1.17", order: "Update dependencies"},
    %{
      type: "issue",
      text: "Issue: crash on empty payload",
      order: "Repair the crash on an empty payload"
    }
  ]

  @doc "The ID of the running demo Factory Agent."
  def factory, do: :persistent_term.get({__MODULE__, :factory}, nil)
  def idea(index), do: Enum.at(@ideas, index)

  @doc """
  Starts the demo Factory Agent. Each start uses a new Agent ID, so that a
  restart begins with an empty floor.
  """
  def start(runtime \\ []) do
    id = "software_factory-#{System.unique_integer([:positive])}"
    runtime = Keyword.merge([pubsub: JidoFactory.PubSub, topic: "factory:" <> id], runtime)
    {:ok, ^id} = Factory.start(JidoFactory.Jido, JidoFactory.Factory, id: id, runtime: runtime)
    :persistent_term.put({__MODULE__, :factory}, id)

    JidoFactory.Factories.put(id, %{
      title: "Software factory (demo)",
      demo: true
    })

    {:ok, id}
  end

  @doc "Stops the demo Factory Agent and starts a new one."
  def restart do
    Factory.stop(factory())
    start()
  end

  # ---------------------------------------------------------------- driver

  @doc "Mock sources: one idea in about 30 seconds, one GitHub signal in about 11 seconds."
  def sources(%{t: t, counts: counts}, memo) do
    memo = Map.merge(%{idea_at: 0.0, signal_at: 1.0, ideas: 0, signals: 0}, memo)
    count = &Map.get(counts, &1, 0)

    {ideas, memo} =
      if t >= memo.idea_at and count.(:ready) < 7 and count.(:ideaq) < 2 do
        index = rem(memo.ideas, length(@ideas))
        idea = idea(index)
        chat? = String.starts_with?(idea.text, "\"")

        item = %{
          title: idea.text,
          data: %{
            idea: index,
            text: idea.text,
            chat: chat?,
            source: if(chat?, do: "Chat prompt", else: "Idea")
          }
        }

        {[%{source: if(chat?, do: :chat, else: :ideas), item: item}],
         %{memo | idea_at: t + 30, ideas: memo.ideas + 1}}
      else
        {[], memo}
      end

    {signals, memo} =
      if t >= memo.signal_at and count.(:ready) < 6 and count.(:inbox) < 4 do
        n = memo.signals + 1
        signal = Enum.at(@signals, rem(n - 1, length(@signals)))
        repo = if rem(div(n, 2), 2) == 1, do: "jido", else: "jido_signal"
        source = %{"issue" => :issues, "dep" => :deps, "sec" => :security}[signal.type]

        item = %{
          title: signal.text,
          data: %{sig_type: signal.type, repo: repo, text: signal.text, order: signal.order}
        }

        {[%{source: source, item: item}],
         %{memo | signal_at: t + if(signal[:pair], do: 1.6, else: 11.0), signals: n}}
      else
        {[], memo}
      end

    {ideas ++ signals, memo}
  end

  @doc "Gives a new item its ID, its label, and its scenario flags."
  def decorate(%{type: :idea} = item, n),
    do: %{item | id: "PLAN-#{n}", label: "P#{n}", data: Map.put(item.data, :n, n)}

  def decorate(%{type: :plan} = item, _n), do: item

  def decorate(%{type: :signal} = item, n),
    do: %{item | id: "SIG-#{n}", data: Map.put(item.data, :n, n)}

  def decorate(%{type: :case} = item, n),
    do: %{item | id: "MC-#{40 + n}", label: "C#{40 + n}", data: Map.put(item.data, :k, n)}

  # Orders carry the abnormal events, so that each one shows without a trigger.
  # A reject and a stop come again each sixth order, so the floor always has work for a player.
  def decorate(%{type: :order} = item, n) do
    flags =
      %{}
      |> flag(:reject, rem(n, 6) == 2)
      |> flag(:andon, rem(n, 6) == 3)
      |> flag(:split, item.label == "P1.3")

    %{
      item
      | id: "WO-#{100 + n}",
        data: Map.merge(item.data, %{n: n, flags: Map.merge(item.data[:flags] || %{}, flags)})
    }
  end

  def decorate(item, _n), do: item

  defp flag(flags, key, true), do: Map.put(flags, key, true)
  defp flag(flags, _key, false), do: flags

  @doc "The decision of a mock person at a gate, in automatic mode."
  def decide(%{id: :triage}, %{data: %{sig_type: "issue", k: k}}) when rem(k, 5) == 0,
    do: %{decision: "defer"}

  def decide(%{id: :triage}, %{data: %{sig_type: "issue", k: k}}) when rem(k, 4) == 1,
    do: %{decision: "close"}

  def decide(%{id: :triage}, _item), do: %{decision: "order"}

  def decide(%{id: :review}, %{data: %{flags: %{reject: true} = flags}})
      when not is_map_key(flags, :reject_done), do: %{decision: "reject"}

  def decide(%{id: :accept}, _item), do: %{decision: "accept"}
  def decide(_step, _item), do: %{decision: "approve"}

  # --------------------------------------------------------------- scenario

  @before %{
    andon: [:implement, :design, :prepare, :ready],
    reject: [:review, :reviewq, :audit, :check, :implement, :design, :prepare, :ready],
    split: [:deliver, :review, :reviewq, :audit, :check, :implement, :design, :prepare, :ready]
  }

  @doc "Sets a scenario flag on the nearest order that can still show it, or on the next new order."
  def trigger(flag) when is_map_key(@before, flag) do
    nodes = @before[flag]
    last = hd(nodes)
    items = Factory.snapshot(factory()).items

    eligible =
      Enum.find_value(nodes, fn node ->
        Enum.find(items, fn item ->
          flags = item.data[:flags] || %{}

          item.type == :order and item.node == node and not is_map_key(flags, flag) and
            (node != last or item.phase in [:moving, :work, :waiting]) and
            (flag != :split or length(item.data.targets) == 2)
        end)
      end)

    case eligible do
      nil ->
        Factory.pending(factory(), :order, %{flag => true})

      item ->
        Factory.update_data(
          factory(),
          item.id,
          &Map.update(&1, :flags, %{flag => true}, fn flags -> Map.put(flags, flag, true) end)
        )
    end

    eligible && eligible.id
  end
end
