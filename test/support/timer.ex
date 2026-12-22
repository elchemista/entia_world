defmodule Playground.Timer do
  @moduledoc false
  use Ecto.Schema
  @behaviour EntiaWorld.Deadlines
  alias EntiaDB.Ecto, as: Records
  alias EntiaDB.Transaction
  alias Playground.CitizenRecord

  @primary_key {:id, :string, autogenerate: false}
  schema "timers" do
    field(:unique_key, :string)
    field(:fort, :string)
    field(:kind, :string, default: "pay")
    field(:due_at, :utc_datetime_usec)
    field(:retry_at, :utc_datetime_usec)
    field(:status, :string, default: "pending")
    field(:attempts, :integer, default: 0)
    field(:last_error, :string)
  end

  @impl true
  def address(timer), do: {:fort, timer.fort}

  # The effect always comes first, to show that a refusal undoes it.
  @impl true
  def resolve(timer, _at) do
    {:ok, [{guard, _}]} = Records.read(Transaction.database(), CitizenRecord, ["guard"])
    Records.stage_record(%{guard | gold: guard.gold + 1}, :update)

    case timer.kind do
      "pay" -> :ok
      "refuse" -> Transaction.rollback(:gate_closed)
      "crash" -> raise "a cannon misfired"
    end
  end

  @impl true
  def retry(:gate_closed, attempts) when attempts < 3, do: attempts * 60
  def retry(_, _), do: :give_up

  @impl true
  def failed(timer, reason, _at) do
    note = "#{timer.id} #{timer.status}: #{inspect(reason)}"
    Records.stage_record(%CitizenRecord{id: "scribe", note: note}, :put)
  end
end
