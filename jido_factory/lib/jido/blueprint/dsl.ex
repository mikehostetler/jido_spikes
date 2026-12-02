defmodule Jido.Blueprint.DSL do
  @moduledoc """
  The module DSL for `Jido.Blueprint`.

      defmodule MyApp.Blueprints.Support do
        use Jido.Blueprint, name: "support"

        types do
          item :ticket, resource: MyApp.Ticket
        end

        zone :desk do
          source :email, emits: :ticket, signal: "email.received"
          agent :lead, module: MyApp.Lead, limit: 3

          flow :answer, accepts: :ticket, admit: :lead do
            queue :inbox, owner: :lead
            station :draft, action: MyApp.Draft
            gate :approve, await: "answer.approval", by: :person
            sink :sent
          end
        end
      end

  The module gets a `blueprint/0` function that returns the validated value.
  The DSL lowers to the same map data that `Jido.Blueprint.new/1` accepts.
  """

  defmacro __using__(opts) do
    quote do
      import Jido.Blueprint.DSL
      Module.register_attribute(__MODULE__, :jido_blueprint_types, accumulate: true)
      Module.register_attribute(__MODULE__, :jido_blueprint_zones, accumulate: true)
      Module.register_attribute(__MODULE__, :jido_blueprint_places, accumulate: true)
      @jido_blueprint_opts unquote(opts)
      @before_compile Jido.Blueprint.DSL
    end
  end

  defmacro __before_compile__(_env) do
    quote do
      @doc "Returns the validated Blueprint value."
      def blueprint do
        Jido.Blueprint.new!(%{
          name: @jido_blueprint_opts[:name],
          revision: @jido_blueprint_opts[:revision] || 1,
          module: __MODULE__,
          types: Map.new(Enum.reverse(@jido_blueprint_types)),
          zones: Enum.reverse(@jido_blueprint_zones),
          layout: Map.new(@jido_blueprint_places)
        })
      end
    end
  end

  defmacro types(do: block), do: block

  @doc """
  Declares the layout: the grid position of each part that you want to place.

      layout do
        place :inbox, at: {2, 2}
        place :draft, at: {4, 2}
      end

  The section is optional. A part with no `place` gets an automatic position.
  """
  defmacro layout(do: block), do: block

  defmacro place(id, opts) do
    quote do: @jido_blueprint_places({unquote(id), Keyword.fetch!(unquote(opts), :at)})
  end

  @doc "Declares an item type. Use `resource:` for a stored type and `fields:` for a transient type."
  defmacro item(id, opts) do
    quote do: @jido_blueprint_types({unquote(id), Map.new(unquote(opts))})
  end

  defmacro zone(id, opts \\ [], do: block) do
    quote do
      @jido_blueprint_parts []
      unquote(block)

      @jido_blueprint_zones Map.merge(
                              %{id: unquote(id), parts: Enum.reverse(@jido_blueprint_parts)},
                              Map.new(unquote(opts))
                            )
    end
  end

  for kind <- [:source, :agent, :store, :branch] do
    defmacro unquote(kind)(id, opts \\ []) do
      kind = unquote(kind)

      quote do
        @jido_blueprint_parts [
          Map.merge(%{kind: unquote(kind), id: unquote(id)}, Map.new(unquote(opts)))
          | @jido_blueprint_parts
        ]
      end
    end
  end

  defmacro flow(id, opts, do: block) do
    quote do
      @jido_blueprint_steps []
      unquote(block)

      @jido_blueprint_parts [
        Map.merge(
          %{kind: :flow, id: unquote(id), steps: Enum.reverse(@jido_blueprint_steps)},
          Map.new(unquote(opts))
        )
        | @jido_blueprint_parts
      ]
    end
  end

  for kind <- [:queue, :station, :gate, :sink] do
    defmacro unquote(kind)(id, opts \\ []) do
      kind = unquote(kind)

      quote do
        @jido_blueprint_steps [
          Map.merge(%{kind: unquote(kind), id: unquote(id)}, Map.new(unquote(opts)))
          | @jido_blueprint_steps
        ]
      end
    end
  end
end
