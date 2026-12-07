defmodule JidoFactory.Stores do
  @moduledoc """
  The data stores of the demo Factory. Each store is one Ash Resource.

  The resources use the ETS data layer, so the demo needs no database.
  """
  use Ash.Domain, validate_config_inclusion?: false

  resources do
    resource JidoFactory.Stores.Plan
    resource JidoFactory.Stores.Case
    resource JidoFactory.Stores.WorkOrder
    resource JidoFactory.Stores.Document
    resource JidoFactory.Stores.BeamWeaverOrder
    resource JidoFactory.Stores.HozenCase
    resource JidoFactory.Stores.HozenVariant
    resource JidoFactory.Stores.HozenScratch
  end

  def fetch(resource, id) do
    case Ash.get(resource, id) do
      {:ok, record} -> record
      _ -> nil
    end
  end

  def list(resource),
    do: resource |> Ash.read!() |> Enum.sort_by(& &1.updated_at, {:desc, DateTime})
end

defmodule JidoFactory.Stores.Record do
  @moduledoc "The shape that the Factory needs from a store: an ID, a title, a state, and data."

  defmacro __using__(_opts) do
    quote do
      use Ash.Resource, domain: JidoFactory.Stores, data_layer: Ash.DataLayer.Ets

      ets do
        private? false
      end

      attributes do
        attribute :id, :string, primary_key?: true, allow_nil?: false, public?: true
        attribute :title, :string, public?: true
        attribute :state, :string, public?: true
        attribute :data, :map, default: %{}, public?: true
        update_timestamp :updated_at
      end

      actions do
        defaults [:read, :destroy]

        create :put do
          accept [:id, :title, :state, :data]
          upsert? true
        end
      end
    end
  end
end

defmodule JidoFactory.Stores.Plan do
  @moduledoc "A plan: an idea, an epic, and its tickets."
  use JidoFactory.Stores.Record
end

defmodule JidoFactory.Stores.Case do
  @moduledoc "A maintenance case: one condition with its signals and evidence."
  use JidoFactory.Stores.Record
end

defmodule JidoFactory.Stores.WorkOrder do
  @moduledoc "A work order: one expected result with its targets."
  use JidoFactory.Stores.Record
end

defmodule JidoFactory.Stores.Document do
  @moduledoc "A document: the item type of a designed factory, with the results of each station."
  use JidoFactory.Stores.Record
end

defmodule JidoFactory.Stores.BeamWeaverOrder do
  @moduledoc "A BeamWeaver work order: the request, the candidate, the decision, and the receipt."
  use JidoFactory.Stores.Record
end

defmodule JidoFactory.Stores.HozenCase do
  @moduledoc "A Hozen maintenance case: the target, the recommendation, the action, and the proof."
  use JidoFactory.Stores.Record
end

defmodule JidoFactory.Stores.HozenVariant do
  @moduledoc "The cases of a Hozen variant factory. A variant does not write to the store of the current factory."
  use JidoFactory.Stores.Record
end

defmodule JidoFactory.Stores.HozenScratch do
  @moduledoc "The cases of one Hozen evidence run. Each run clears it."
  use JidoFactory.Stores.Record
end
