defmodule Playground.Pilot do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :string, autogenerate: false}
  schema "pilots" do
    field(:rival, :string)
    field(:duels, :integer, default: 0)
  end

  use EntiaWorld.Actor,
    type: :pilot,
    world: {__MODULE__, :world},
    record: [schema: __MODULE__]

  runtime :resident, idle_timeout: 60
  field :rival, :string
  field :duels, :integer, default: 0
  on :challenged, run: :answer, at: :pilot, now: true
  on :welcomed, run: :duel, at: :pilot

  # A game keeps its open world somewhere. A test keeps its own.
  @doc false
  def world, do: Process.get(__MODULE__)

  @impl true
  def authorize(_, who, %{id: id}), do: if(who == id, do: :ok, else: {:error, :forbidden})

  action duel(ctx) do
    ctx |> set(:duels, ctx.state.duels + 1) |> emit(:fought, pilot: ctx.id)
  end

  action answer(_, ctx), do: ctx |> duel() |> emit(:challenged, pilot: ctx.state.rival)
end
