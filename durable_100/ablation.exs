# Independent diagnostic. No database is required.
for file <- ["fixtures", "frontier"], do: Code.require_file(file <> ".exs", __DIR__)
alias Spike.{Engine, Fixtures, Frontier}
Fixtures.setup()

for shape <- [:serial, :late, :effects, :join], filter <- [:all, :no_parents, :no_join_inputs] do
  :ets.delete_all_objects(:spike_counts)
  base = Engine.base(shape, Fixtures.signal("ablation"))

  flat =
    try do
      Engine.drive(Engine.seed(base), 0, fn n, w ->
        if n == 50, do: throw({:cut, Frontier.capture(w)})
      end)
    catch
      {:cut, flat} -> flat
    end

  cut =
    Map.reject(flat, fn {k, _} ->
      case filter do
        :no_parents -> match?({:parent, _}, k)
        :no_join_inputs -> match?({:edge, _, _, :joined}, k)
        :all -> false
      end
    end)

  {outcome, n} =
    try do
      {:done, out, n} = Engine.drive(Frontier.restore(base, cut), 50, fn _, _ -> :ok end)

      expected =
        if shape == :effects,
          do: {:ok, Fixtures.expected(shape), [{:effect, 3}, {:effect, 50}, {:effect, 90}]},
          else: {:ok, Fixtures.expected(shape)}

      {if(
         out == expected and map_size(Fixtures.counts()) == 100 and
           Enum.all?(Fixtures.counts(), fn {_, n} -> n == 1 end),
         do: :pass,
         else: :wrong_result
       ), n}
    rescue
      _ -> {:restore_error, map_size(Fixtures.counts())}
    end

  row = %{
    shape: shape,
    filter: filter,
    bytes: byte_size(:erlang.term_to_binary(cut)),
    outcome: outcome,
    actions: n
  }

  IO.puts(Jason.encode!(row))
  if filter == :all and outcome != :pass, do: raise("full frontier failed")
end
