defmodule Spike.RealAPI.Boundary do
  alias Runic.Runner
  alias Runic.Workflow.{RunnableCompleted, RunnableFailed, ExecutionUncertain}

  def open(instruction) do
    {:ok, flow} = Jido.Flow.Preparation.from_instruction(instruction)
    Process.put(__MODULE__, {MapSet.new(Map.keys(flow.components)), nil})
  end

  # This worker uses manual dispatch and has a single operation owner. Once it
  # reports zero active units, no other caller can dispatch work before :step.
  # Checking for idle *before* examining the graph avoids a completion race.
  def advance(runner, id, when_idle) do
    case Runner.admission_status(runner, id) do
      {:ok, %{active_units: 0}} -> when_idle.()
      {:ok, %{active_units: n}} when n > 0 -> :running
      error -> error
    end
  end

  def checkpoint(runner, id, wf) do
    {names, previous} = Process.get(__MODULE__)

    mark =
      Enum.reduce(wf.runnable_events, {0, 0}, fn
        %RunnableCompleted{node_hash: h}, {done, failed} ->
          if MapSet.member?(names, Map.get(wf.graph.vertices[h] || %{}, :name)),
            do: {done + 1, failed},
            else: {done, failed}

        %RunnableFailed{}, {done, failed} ->
          {done, failed + 1}

        %ExecutionUncertain{}, {done, failed} ->
          {done, failed + 1}

        _, acc ->
          acc
      end)

    # A host-visible wait or its resolution must survive a crash even if it did
    # not complete another component. The settled/terminal path also flushes.
    next = {mark, Jido.Exec.Runtime.pending_waits(wf)}

    if next == previous do
      :ok
    else
      with :ok <- Runner.checkpoint(runner, id) do
        Process.put(__MODULE__, {names, next})
        :ok
      end
    end
  end
end
