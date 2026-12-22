defmodule Tavern do
  @moduledoc "An inn with guests, a cat, chairs that listen and a kitchen that keeps time."
  use EntiaWorld.World
  actor Tavern.Guest
  actor Tavern.Cat
  actor Tavern.Chair
  actor Tavern.Kitchen

  @doc "Open the inn, with its kitchen awake to what comes due."
  def open(path) do
    {:ok, world} = EntiaWorld.create(__MODULE__, path: path)
    :ok = EntiaDB.Ecto.prepare(world.db, Tavern.Dish, unique: [:unique_key])
    :ignore = EntiaWorld.Inboxes.start_link(fn -> [{world, :kitchen}] end)
    world
  end
end
