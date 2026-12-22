defmodule EntiaWorld.Deadlines do
  @moduledoc """
  Work that must happen at an instant, once, whoever is connected.

  A deadline is an ordinary record of the application, so a screen can list what
  is about to happen. It is written in the same commit as a message for the
  actor that will settle it. EntiaDB wakes that actor at the right time, after a
  restart too. The effects, the new state of the record and the acknowledgement
  are one commit: a crash repeats all of it or nothing.

  When the work is refused its effects are undone and the record says why. The
  application decides whether to try again and when. There is nothing to sweep:
  a deadline is pending with its message in the queue, or it is over.

  The schema needs `:id`, a unique `:unique_key`, `:due_at`, `:retry_at`,
  `:status` ("pending", "completed" or "failed"), `:attempts` and `:last_error`.

      defmodule Game.Timer do
        use Ecto.Schema
        @behaviour EntiaWorld.Deadlines
        # ... schema ...
        def address(timer), do: {:fort, timer.fort_id}
        def resolve(timer, at), do: Game.Forts.finish!(timer.fort_id, at)
        def retry(_reason, attempts), do: if(attempts < 5, do: attempts * 30, else: :give_up)
        def failed(timer, reason, _at), do: Game.warn(timer, reason)
      end

      # in an action, or `Deadlines.put(world, [timer])` in a transaction
      action besiege(_, ctx) do
        set_deadline(ctx, %Game.Timer{unique_key: "fort:7", due_at: at, fort_id: 7})
      end

      # in the actor that settles it
      settles Game.Timer

  `settles` is all the actor needs. One that has to prepare something first can
  declare `trait(:atomic_mail)` and call `deliver/4` from its own
  `handle_message("deadline", %{"id" => id}, ctx)`.

  `resolve/2`, or `resolve/3` with the world, runs in the process of the actor. It can change records and act on
  other actors, not on the one that is running it.
  """
  alias EntiaDB.Ecto, as: Objects
  alias EntiaDB.Transaction
  alias EntiaWorld.{Actor, World}
  require Logger
  @compile {:no_warn_undefined, EntiaDB.Ecto}

  @type deadline :: struct()

  @doc "The actor that settles it. The answer must not change while it is pending."
  @callback address(deadline()) :: Actor.address()
  @doc "Apply the effects in the current transaction. Raise or roll back to refuse."
  @callback resolve(deadline(), DateTime.t()) :: term()
  @doc "The same, for effects on the actors of the world that holds the deadline."
  @callback resolve(deadline(), DateTime.t(), World.t()) :: term()
  @optional_callbacks resolve: 2, resolve: 3
  @doc "Seconds before the next attempt, given how many have failed."
  @callback retry(reason :: term(), attempts :: pos_integer()) :: non_neg_integer() | :give_up
  @doc "The last attempt failed. Runs in the commit that records it."
  @callback failed(deadline(), reason :: term(), DateTime.t()) :: term()

  @doc """
  Store deadlines of one schema and queue their messages, in the caller's
  transaction. One whose `unique_key` is already known, even if it is over, is
  not scheduled again. Returns the stored records.
  """
  @spec put(World.t(), [deadline()]) :: [deadline()]
  def put(_, []), do: []

  def put(world, [%schema{} | _] = deadlines) do
    keys = Enum.map(deadlines, & &1.unique_key)
    {:ok, rows} = Objects.indexed_many(world.db, schema, :unique_key, keys)
    known = Map.new(rows, fn {row, _} -> {row.unique_key, row} end)

    deadlines
    |> Enum.uniq_by(& &1.unique_key)
    |> Enum.map(fn deadline ->
      known[deadline.unique_key] || deadline |> Objects.stage_record(:insert, []) |> arm()
    end)
  end

  @doc """
  Settle a deadline from the message of its actor. Returns `:ok` when it ran or
  failed, `:early` when it was put off because the clock went back, and `:over`
  when an earlier delivery had already settled it.
  """
  @spec deliver(World.t(), module(), term(), DateTime.t()) :: :ok | :early | :over
  def deliver(world, schema, id, at \\ DateTime.utc_now()) do
    case due(world, schema, id, at) do
      {:early, deadline} ->
        # This delivery consumes the message: leave another in its place.
        arm(deadline)
        :early

      {:due, deadline} ->
        settle(world, deadline, at)

      :over ->
        :over
    end
  end

  @doc "Settle a deadline outside its actor, in its own transaction. For tools and tests."
  @spec run(World.t(), module(), term(), DateTime.t()) ::
          {:ok, :ok | :early | :over} | {:error, term()}
  def run(world, schema, id, at) do
    World.transaction(world, fn ->
      case due(world, schema, id, at) do
        {:due, deadline} -> settle(world, deadline, at)
        {:early, _} -> :early
        :over -> :over
      end
    end)
  end

  defp due(world, schema, id, at) do
    case load(world, schema, id) do
      %{status: "pending"} = deadline ->
        if DateTime.after?(effective(deadline), at),
          do: {:early, deadline},
          else: {:due, deadline}

      _ ->
        :over
    end
  end

  @doc "Try a failed deadline again from an instant, with its attempts forgotten."
  @spec revive(deadline(), DateTime.t()) :: deadline()
  def revive(%{status: "failed"} = deadline, at),
    do: arm(update(deadline, status: "pending", attempts: 0, retry_at: at))

  def revive(_, _), do: Transaction.rollback(:deadline_not_failed)

  @doc "When it can run: its instant, or the later one of the next attempt."
  @spec effective(deadline()) :: DateTime.t()
  def effective(%{due_at: due, retry_at: nil}), do: due
  def effective(%{due_at: due, retry_at: retry}), do: Enum.max([due, retry], DateTime)

  defp settle(world, %schema{} = deadline, at) do
    # A lost race refuses the whole transaction and never arrives here.
    case Transaction.savepoint(fn -> attempt(world, deadline, at) end) do
      {:ok, _} ->
        attempts = deadline.attempts + 1
        update(deadline, status: "completed", attempts: attempts, retry_at: nil, last_error: nil)

      {:error, reason} ->
        refuse(schema, deadline, reason, at)
    end

    :ok
  end

  defp attempt(world, %schema{} = deadline, at) do
    if function_exported?(schema, :resolve, 3),
      do: schema.resolve(deadline, at, world),
      else: schema.resolve(deadline, at)
  rescue
    error ->
      Logger.error(
        "Deadline #{inspect(schema)} #{deadline.id} failed: " <>
          Exception.format(:error, error, __STACKTRACE__)
      )

      Transaction.rollback(error.__struct__)
  end

  defp refuse(schema, deadline, reason, at) do
    attempts = deadline.attempts + 1
    error = reason |> inspect() |> String.slice(0, 120)

    case schema.retry(reason, attempts) do
      :give_up ->
        deadline
        |> update(status: "failed", attempts: attempts, last_error: error)
        |> schema.failed(reason, at)

      seconds ->
        retry_at = DateTime.add(at, seconds)
        arm(update(deadline, attempts: attempts, retry_at: retry_at, last_error: error))
    end
  end

  # The first millisecond at or after the instant.
  defp arm(%schema{} = deadline) do
    {type, id} = schema.address(deadline)
    at = Integer.floor_div(DateTime.to_unix(effective(deadline), :microsecond) + 999, 1000)

    :ok =
      Transaction.stage(
        {:send, {:actor, type, id}, :deadline,
         %{"of" => schema.__schema__(:source), "id" => deadline.id}, at: at}
      )

    deadline
  end

  defp load(world, schema, id) do
    case Objects.read(world.db, schema, [id]) do
      {:ok, [{row, _}]} -> row
      {:ok, _} -> nil
      {:error, reason} -> Transaction.rollback(reason)
    end
  end

  defp update(deadline, changes),
    do: deadline |> struct!(changes) |> Objects.stage_record(:update, [])
end
