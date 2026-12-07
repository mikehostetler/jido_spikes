defmodule Spike.Action do
  use Jido.Action, name: "durable_probe_action"

  def run(%{i: i, value: value} = p, _) do
    order = :ets.update_counter(:spike_counts, :entered, 1, {:entered, 0})

    case :ets.lookup(:spike_counts, :barrier) do
      [{:barrier, ^order, owner}] ->
        send(owner, {:boundary, self(), i})

        receive do
          :proceed -> :ok
        end

      _ ->
        :ok
    end

    :ets.update_counter(:spike_counts, {:action, i}, 1, {{:action, i}, 0})

    n =
      value + 1 + Map.get(p, :early, 0) +
        Enum.sum(Map.take(p, [:b2, :b3, :b4, :b5, :b6, :b7, :b8, :b9]) |> Map.values())

    out = if p[:large], do: %{n: n, blob: Spike.Fixtures.payload(i)}, else: %{n: n}
    if p[:effect], do: {:ok, out, [{:effect, i}]}, else: {:ok, out}
  end
end

defmodule Spike.Fixtures do
  def payload(i), do: :persistent_term.get({__MODULE__, i})

  def setup do
    :ets.new(:spike_counts, [:named_table, :public, :set])

    for i <- 1..100 do
      # Different repeatable 16 KiB values that PostgreSQL cannot compress away.
      bytes = for k <- 1..512, into: <<>>, do: :crypto.hash(:sha256, <<i::32, k::32>>)
      :persistent_term.put({__MODULE__, i}, bytes)
    end

    for shape <- [:serial, :large, :join, :late, :effects, :wait], do: compile(shape)
  end

  def flow(shape), do: Module.concat(Spike, "Flow#{shape}")
  def input, do: %{n: 0}
  def signal(id), do: Jido.Signal.new!("spike.start", input(), source: "/benchmark", id: id)
  def expected(:join), do: %{n: 100}
  def expected(:concurrent), do: %{n: 292}
  def expected(:late), do: %{n: 103}
  def expected(:large), do: %{n: 100, blob: payload(100)}
  def expected(_), do: %{n: 100}

  def counts do
    for {{:action, i}, n} <- :ets.tab2list(:spike_counts), into: %{}, do: {i, n}
  end

  def compile(shape) do
    steps =
      for i <- 1..100 do
        prev =
          cond do
            shape == :join and i == 100 -> "result(\"s11\", :n)"
            i == 1 or (shape == :join and rem(i - 1, 11) == 0) -> "input(:n)"
            true -> ~s[result("s#{i - 1}", :n)]
          end

        extra =
          cond do
            shape == :join and i == 100 ->
              # The last Action consumes all nine branch ends.
              Enum.map_join(2..9, "", fn j -> ~s[, b#{j}: result("s#{11 * j}", :n)] end)

            shape == :late and i == 90 ->
              ~s[, early: result("s3", :n)]

            shape == :large ->
              ", large: true"

            shape == :effects and i in [3, 50, 90] ->
              ", effect: true"

            true ->
              ""
          end

        wait =
          if shape == :wait and i == 51,
            do: ~s[await "approval", event: "spike.approved", needs: "s50"],
            else: ""

        after_wait = if shape == :wait and i == 51, do: ~s[, needs: "approval"], else: ""

        [
          wait,
          ~s[step "s#{i}", action: Spike.Action, params: %{i: #{i}, value: #{prev}#{extra}}#{after_wait}]
        ]
      end

    code =
      [
        "defmodule #{inspect(flow(shape))} do",
        ~s[use Jido.Flow, name: "durable_#{shape}"],
        "flow do",
        steps,
        ~s[output result("s100")],
        "end",
        "end"
      ]
      |> List.flatten()
      |> Enum.join("\n")

    Code.compile_string(code)
  end
end
