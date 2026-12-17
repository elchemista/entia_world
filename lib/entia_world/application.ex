defmodule EntiaWorld.Application do
  @moduledoc false
  use Application

  @impl true
  def start(_, _) do
    children = [
      {Registry, keys: :unique, name: EntiaWorld.Registry},
      {DynamicSupervisor, name: EntiaWorld.Worlds, strategy: :one_for_one}
    ]

    Supervisor.start_link(children, strategy: :rest_for_one, name: EntiaWorld.Supervisor)
  end
end
