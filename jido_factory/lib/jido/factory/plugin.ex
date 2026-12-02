defmodule Jido.Factory.Plugin do
  @moduledoc """
  The Plugin that makes a Jido Agent a Factory.

  The Plugin config is the Factory profile: `:blueprint`, `:driver`, and
  `:floor`. The Plugin supervises one `Jido.Factory.Runtime` under the Agent.
  When the Agent admits a `factory.*` Signal, the Plugin runs that command on
  the runtime and gives the result to the route handler.
  """
  use Jido.Plugin, id: "jido.factory", vsn: 1

  alias Jido.Factory.Runtime
  alias Jido.Plugin.Context.Admission
  alias Jido.Plugin.Init

  @impl true
  def validate_options(opts) do
    # A base definition has no blueprint. `Jido.Factory.define/2` adds one as JSON.
    if is_atom(opts[:blueprint]) and is_atom(opts[:driver]) and
         (is_nil(opts[:blueprint_json]) or is_binary(opts[:blueprint_json])),
       do: :ok,
       else:
         {:error,
          Jido.Error.validation_error(
            "A Factory profile has a blueprint module or blueprint JSON, and a driver module",
            kind: :config
          )}
  end

  @impl true
  def child_spec(%Init{} = init), do: Supervisor.child_spec({Runtime, init}, id: init.module)

  @impl true
  def await_ready(runtime, _opts), do: Runtime.ready(runtime)

  @impl true
  def admit(runtime, %Admission{signal: %{type: "factory." <> _ = type, data: data}}, _opts),
    do: {:ok, Runtime.command(runtime, type, data)}

  def admit(_runtime, %Admission{}, _opts), do: {:ok, nil}
end
