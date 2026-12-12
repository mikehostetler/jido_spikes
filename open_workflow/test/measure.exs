# Run with Jido's test build and its current checkout.
alias Jido.{Exec, OpenWorkflow}

defmodule OpenWorkflow.Measure do
  def run(count, mode) do
    source = if mode == :jq, do: %{"count" => "${ .count + 1 }"}, else: %{"count" => 1}
    tasks = for index <- 1..count, do: %{"task#{index}" => %{"set" => source}}

    document = %{
      "document" => %{"dsl" => "1.1.0", "namespace" => "spikes", "name" => "measure", "version" => "1.0.0"},
      "do" => tasks
    }

    {:ok, flow} = OpenWorkflow.compile(document)
    expected = if mode == :jq, do: count, else: 1
    input = %{"count" => 0}
    {:ok, %{"count" => ^expected}} = Exec.run(flow, input)

    times =
      for _ <- 1..7 do
        {microseconds, {:ok, %{"count" => ^expected}}} = :timer.tc(fn -> Exec.run(flow, input) end)
        microseconds / 1_000
      end

    IO.puts("#{mode},#{count},#{map_size(flow.components)},#{Float.round(Enum.at(Enum.sort(times), 3), 2)}")
  end
end

IO.puts("profile,tasks,flow_components,median_exec_ms")
for count <- [1, 10, 50], mode <- [:literal, :jq], do: OpenWorkflow.Measure.run(count, mode)
