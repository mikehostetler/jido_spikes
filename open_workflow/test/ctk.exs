ExUnit.start()
Code.require_file("call_fixtures.exs", __DIR__)

defmodule Jido.OpenWorkflow.CTK.Gherkin do
  @moduledoc false

  @scenarios ~r/^\s*Scenario: (.+)$/m
  @steps ~r/^\s*(Given|And|When|Then) ([^\n]+)(?:\n\s*"""yaml\n(.*?)^\s*""")?/ms

  def read(path) do
    [header | parts] = Regex.split(@scenarios, File.read!(path), include_captures: true)
    false = Regex.match?(~r/^\s*Scenario Outline:/m, header)

    parts
    |> Enum.chunk_every(2)
    |> Enum.map(fn [title, body] ->
      [_, name] = Regex.run(@scenarios, title)

      steps =
        @steps
        |> Regex.scan(body)
        |> Enum.map(fn [_full, _keyword, step | block] -> {step, List.first(block)} end)

      {Path.basename(path, ".feature"), name, steps}
    end)
  end

  def yaml(value) do
    source = value |> String.split("\n") |> Enum.reject(&(String.trim(&1) == ""))
    indent = source |> Enum.map(&(byte_size(&1) - byte_size(String.trim_leading(&1)))) |> Enum.min()
    source |> Enum.map_join("\n", &binary_part(&1, indent, byte_size(&1) - indent)) |> YamlElixir.read_from_string!()
  end
end

defmodule Jido.OpenWorkflow.CTKTest do
  use ExUnit.Case, async: false

  alias Jido.{Action.Output, Exec, OpenWorkflow}
  alias Jido.OpenWorkflow.CTK.{Gherkin, HTTP, OpenAPI}

  @fixture_dir Path.expand("../fixtures/ctk/features", __DIR__)
  @scenarios @fixture_dir |> Path.join("*.feature") |> Path.wildcard() |> Enum.flat_map(&Gherkin.read/1)
  @calls %{"http" => HTTP, "openapi" => OpenAPI}
  if length(@scenarios) != 27, do: raise("expected 27 pinned upstream scenarios")

  for {feature, name, steps} <- @scenarios do
    classification =
      cond do
        feature in ["call", "try"] or (feature == "data-flow" and name != "Input Filtering") -> :fixture_transport
        true -> :native
      end

    @tag classification: classification

    test "#{feature} / #{name}" do
      Enum.reduce(unquote(Macro.escape(steps)), %{}, &step/2)
    end
  end

  defp step({"a workflow with definition:", yaml}, state) do
    assert {:ok, %Jido.Flow{} = flow} = yaml |> Gherkin.yaml() |> OpenWorkflow.compile(calls: @calls)
    Map.put(state, :flow, flow)
  end

  defp step({"given the workflow input is:", yaml}, state), do: Map.put(state, :input, Gherkin.yaml(yaml))

  defp step({"the workflow is executed", nil}, state) do
    id = {__MODULE__, make_ref()}
    self = self()
    ref = make_ref()

    :ok =
      :telemetry.attach(
        id,
        [:jido, :open_workflow, :task, :start],
        fn _event, _measurements, meta, {pid, ref} ->
          send(pid, {ref, meta.task})
        end,
        {self, ref}
      )

    try do
      result = Exec.run(state.flow, Map.get(state, :input, %{}), %{}, deadline_ms: 5_000)
      Map.merge(state, %{result: result, tasks: collect_tasks(ref, [])})
    after
      :telemetry.detach(id)
    end
  end

  defp step({"the workflow should complete", nil}, state) do
    success(state.result)
    state
  end

  defp step({"the workflow should complete with output:", yaml}, state) do
    assert success(state.result) == Gherkin.yaml(yaml)
    state
  end

  defp step({"the workflow should fault with error:", yaml}, state) do
    assert {:error, %{details: %{ows_error: actual}}} = state.result
    expected = Gherkin.yaml(yaml)
    assert Map.take(actual, Map.keys(expected)) == expected
    state
  end

  defp step({"the workflow should fault", nil}, state) do
    assert {:error, %{details: %{ows_error: %{"status" => 404}}}} = state.result
    state
  end

  defp step({"the workflow output should have properties " <> fields, nil}, state) do
    result = success(state.result)
    for [_, field] <- Regex.scan(~r/'([^']+)'/, fields), do: assert(present?(result, field))
    state
  end

  defp step({"the workflow output should have a '" <> clause, yaml}, state) do
    case String.split(clause, "'", parts: 2) do
      [field, " property with value:"] ->
        assert get_in(success(state.result), String.split(field, ".")) == Gherkin.yaml(yaml)

      [field, " property containing " <> description] ->
        [count, "items"] = String.split(description)
        assert length(Map.fetch!(success(state.result), field)) == String.to_integer(count)
    end

    state
  end

  defp step({order, nil}, state) do
    case String.split(order, " should run ") do
      [task, "first"] ->
        assert List.first(state.tasks) == task

      [task, "last"] ->
        assert List.last(state.tasks) == task

      [task, "after " <> previous] ->
        left = Enum.find_index(state.tasks, &(&1 == previous))
        right = Enum.find_index(state.tasks, &(&1 == task))
        assert is_integer(left) and is_integer(right) and left < right
    end

    state
  end

  defp success(result) do
    case result do
      {:ok, %Output{value: value}} -> value
      {:ok, value} -> value
      {:ok, value, _effects} -> value
      other -> flunk("expected successful workflow, got: #{inspect(other)}")
    end
  end

  defp present?(result, field),
    do: get_in(result, Enum.map(String.split(field, "."), &Access.key(&1, :absent))) != :absent

  defp collect_tasks(ref, tasks) do
    receive do
      {^ref, task} -> collect_tasks(ref, [task | tasks])
    after
      0 -> Enum.reverse(tasks)
    end
  end
end
