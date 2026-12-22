defmodule Tavern.Dish do
  @moduledoc "A dish on the fire: a record anybody can list, served once at its time."
  use Ecto.Schema
  @behaviour EntiaWorld.Deadlines

  @primary_key {:id, :string, autogenerate: false}
  schema "tavern_dishes" do
    field(:unique_key, :string)
    field(:kitchen, :string)
    field(:guest, :string)
    field(:name, :string)
    field(:due_at, :utc_datetime_usec)
    field(:retry_at, :utc_datetime_usec)
    field(:status, :string, default: "pending")
    field(:attempts, :integer, default: 0)
    field(:last_error, :string)
  end

  @impl true
  def address(dish), do: {:kitchen, dish.kitchen}

  @impl true
  def resolve(dish, _at, world),
    do: Tavern.Guest.eat({world, {:guest, dish.guest}}, %{dish: dish.name}, as: :house)

  # The guest has gone home: nobody waits for this dish.
  @impl true
  def retry(_reason, _attempts), do: :give_up

  @impl true
  def failed(_dish, _reason, _at), do: :ok
end
