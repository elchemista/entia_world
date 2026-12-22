defmodule Playground.CitizenRecord do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :string, autogenerate: false}
  schema "citizens" do
    field(:city, :string)
    field(:gold, :integer, default: 0)
    field(:x, :float, default: 0.0)
    field(:y, :float, default: 0.0)
    field(:note, :string)
  end
end
