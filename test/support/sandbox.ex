defmodule Playground.Sandbox do
  @moduledoc false
  use EntiaWorld.World
  alias Playground.{Beacon, Counter, Policy, Resident}
  space :cartesian, cell_size: 10
  actor Counter
  actor Beacon
  actor Resident
  law Policy, limit: 500
  visibility Policy
end
