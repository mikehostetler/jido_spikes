defmodule Spike.RealAPI.Install do
  # These substitutions wire the experiment into the local VM only. Check each
  # anchor once so that a core version change cannot silently alter the control.
  def load(core, coalesce?) do
    dir = Path.join(core, "lib/jido")
    store = Path.join(dir, "persistence/continuation_store.ex")
    src = File.read!(store)

    src =
      replace(
        src,
        "  def save_fact(hash, value, {id, jido}),",
        """
          def save_fact(hash, value, {{:jido_execution, _, :durable, :flow, _} = id, _jido}) do
            Spike.RealAPI.Journal.stage(id, hash, value)
          end
          def save_fact(hash, value, {id, jido}),
        """
        |> String.trim_trailing()
      )

    src =
      replace(
        src,
        "  def append({:jido_execution, _, _, _, _} = id, events, jido)",
        """
          def append({:jido_execution, _, :durable, :flow, _} = id, events, jido) do
            with {:ok, owner, %{config: profile}} <- registration(jido, id), do: Spike.RealAPI.Journal.append(profile, id, events, owner)
          end

          def append({:jido_execution, _, _, _, _} = id, events, jido)
        """
        |> String.trim_trailing()
      )

    src =
      replace(
        src,
        "  defp load_workflow(profile, id, mode) do",
        """
          defp load_workflow(profile, {:jido_execution, _, :durable, :flow, _} = id, _mode),
            do: Spike.RealAPI.Journal.workflow(profile, id)

          defp load_workflow(profile, id, mode) do
        """
        |> String.trim_trailing()
      )

    src =
      replace(
        src,
        "  defp persist_events(id, events, jido) do",
        """
          defp persist_events({:jido_execution, _, :durable, :flow, _} = id, events, jido) do
            with {:ok, profile} <- config(jido, id), do: Spike.RealAPI.Journal.transition(profile, id, events)
          end

          defp persist_events(id, events, jido) do
        """
        |> String.trim_trailing()
      )

    src =
      replace(
        src,
        "  defp delete_execution(config, id) do",
        """
          defp delete_execution(config, {:jido_execution, _, :durable, :flow, _} = id) do
            with :ok <- Spike.RealAPI.Journal.collect(id), do: delete_legacy(config, id)
          end
          defp delete_execution(config, id), do: delete_legacy(config, id)
          defp delete_legacy(config, id) do
        """
        |> String.trim_trailing()
      )

    Code.compile_string(src, store)
    runtime = Path.join(dir, "durable/runtime.ex")

    runtime_src =
      File.read!(runtime)
      |> replace(
        "                 options,\n                 on_started",
        "                 Keyword.put(options, :spike_saved, saved),\n                 on_started"
      )
      |> replace(
        "    case Runner.resume(runner, id, options) do",
        """
          {saved, options} = Keyword.pop(options, :spike_saved)
          resumed = if saved, do: Runner.start_workflow(runner, id, saved, Keyword.put(options, :resumed, true)), else: {:error, :not_found}
          case resumed do
        """
        |> String.trim_trailing()
      )

    if coalesce? do
      Code.require_file("boundary.exs", __DIR__)

      runtime_src
      |> replace(
        "    owner = Keyword.get(opts, :owner, self())\n    hooks",
        "    Spike.RealAPI.Boundary.open(instruction)\n    owner = Keyword.get(opts, :owner, self())\n    hooks"
      )
      |> replace(
        "    # No step can start",
        """
          Spike.RealAPI.Boundary.advance(runner, id, fn -> advance_idle(runner,id,before_step) end)
        end

        defp advance_idle(runner,id,before_step) do
          # No step can start
        """
        |> String.trim_trailing()
      )
      |> replace(
        "         :ok <- Runner.checkpoint(runner, id),\n         :ok <- before_step.()",
        "         :ok <- Spike.RealAPI.Boundary.checkpoint(runner,id,workflow),\n         :ok <- before_step.()"
      )
      |> Code.compile_string(runtime)
    else
      Code.compile_string(runtime_src, runtime)
    end

    apply(Spike.RealAPI.Ownership, :start, [])
    operation = Path.join(dir, "durable/operation.ex")

    File.read!(operation)
    |> replace(
      "do: execute_owned(jido, execution, config, opts, deadline)",
      "do: Spike.RealAPI.Journal.with_terminal(execution, fn -> execute_owned(jido, execution, config, opts, deadline) end)"
    )
    |> replace(
      ":global.trans(lock, operation, [node()], 0)",
      ":global.trans(lock, fn -> Spike.RealAPI.Ownership.run(ref, operation) end, [node()], 0)"
    )
    |> replace(
      "{:ok, Status.new(execution.ref, workflow)}",
      "Spike.RealAPI.Journal.finish(config, id, execution.ref, workflow)"
    )
    |> replace(
      "alias Jido.Durable.{Execution, Ref, Runtime, Status}",
      "alias Jido.Durable.{Execution, Ref, Runtime}"
    )
    |> Code.compile_string(operation)

    api = Path.join(dir, "durable.ex")
    src = File.read!(api)

    signal_call =
      "Runtime.accept_input(jido, Ref.execution_id(ref), config, input, now_option(opts))"

    src =
      replace(
        src,
        signal_call,
        "Spike.RealAPI.Journal.terminal_input(execution, input, now_option(opts), fn -> " <>
          signal_call <> " end)"
      )

    for {kind, old} <- [
          {:status,
           "    with {:ok, workflow} <- read_checkpoint(jido, ref) do\n      {:ok, Status.new(ref, workflow, active?(jido, ref))}\n    end"},
          {:result,
           "    with {:ok, workflow} <- read_checkpoint(jido, ref) do\n      Jido.Exec.Result.project(workflow)\n    end"}
        ],
        reduce: src do
      s ->
        replace(
          s,
          old,
          """
            with :ok <- validate_ref_instance(jido, ref),
                 {:ok, config} <- persistence(jido) do
              case Spike.RealAPI.Journal.receipt(config, ref, :#{kind}) do
                :open ->
            #{old}
                returned -> returned
              end
            end
          """
          |> String.trim_trailing()
        )
    end
    |> Code.compile_string(api)
  end

  defp replace(src, key, new) do
    [before, after_key] = :binary.split(src, key, [:global])
    before <> new <> after_key
  end
end
