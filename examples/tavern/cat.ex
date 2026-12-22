defmodule Tavern.Cat do
  @moduledoc "Takes the best chair and pays nothing."
  use EntiaWorld.Actor, type: :cat
  ability Tavern.Sitting
  runtime :on_demand, idle_timeout: 1_000
end
