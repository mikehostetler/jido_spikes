defmodule Spike.ParallelAction do
  use Jido.Action, name: "spike_parallel_action"

  def run(p, context) do
    :ets.insert(:spike_counts, {{:overlap, p.i}, self()})
    wait_for_siblings(1000)
    Spike.Action.run(p, context)
  end

  # All three Actions must enter before any is allowed to finish.
  defp wait_for_siblings(left) do
    case :ets.match_object(:spike_counts, {{:overlap, :_}, :_}) do
      [_, _, _] ->
        :ok

      _ when left > 0 ->
        Process.sleep(2)
        wait_for_siblings(left - 1)

      _ ->
        raise("branches did not execute concurrently")
    end
  end
end

defmodule Spike.ParallelJoin do
  use Jido.Action, name: "spike_parallel_join"

  def run(%{members: members}, context) do
    ["a", "b", "c"] = Enum.map(members, & &1.name)
    Spike.Action.run(%{i: 100, value: Enum.sum(Enum.map(members, & &1.value.n))}, context)
  end
end

steps =
  for i <- 1..96 do
    prev = if i == 1, do: "input(:n)", else: ~s[result("s#{i - 1}", :n)]
    ~s[step "s#{i}", action: Spike.Action, params: %{i: #{i}, value: #{prev}}]
  end

Code.compile_string(
  Enum.join(
    ["defmodule Spike.Flowconcurrent do", ~s[use Jido.Flow, name: "spike_concurrent"], "flow do"] ++
      steps ++
      [
        """
          parallel "s97" do
            action "a", Spike.ParallelAction, params: %{i: 97, value: result("s96", :n)}
            action "b", Spike.ParallelAction, params: %{i: 98, value: result("s96", :n)}
            action "c", Spike.ParallelAction, params: %{i: 99, value: result("s96", :n)}
          end
          step "s100", action: Spike.ParallelJoin, params: %{members: result("s97")}
          output result("s100")
          end
          end
        """
      ],
    "\n"
  )
)
