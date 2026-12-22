defmodule EntiaWorld.Observer do
  @moduledoc """
  A bounded projection owned by the calling process. Feed native notifications
  to `World.handle_watch/2`. Only `rows` and the resulting public events belong
  on the wire. Updates converge to the latest state and may coalesce revisions.
  """
  alias EntiaDB, as: DB
  alias EntiaWorld.{Query, Store}

  defstruct [:world, :opts, :owner, :revision, rows: %{}, subscriptions: %{}]

  @type t :: %__MODULE__{}
  @type event ::
          {:entered, map()}
          | {:left, EntiaWorld.Actor.address()}
          | {:changed, EntiaWorld.Actor.address(), map()}

  def open(world, opts) do
    with {:ok, {type, _} = address} <- Query.observer(world, opts[:as]),
         :ok <- Query.known_type(world, type) do
      opts = Keyword.merge(opts, as: address, fresh: true)
      refresh(%__MODULE__{world: world, opts: opts, owner: self()})
    end
  end

  def handle(%{owner: owner}, _) when owner != self(), do: {:error, :wrong_owner}

  def handle(view, {:resync_required, id}) do
    if subscription(view, id) do
      close(view)
      update(view, %{view | subscriptions: %{}})
    else
      :ignore
    end
  end

  def handle(view, {:delta, id, revision, _}) do
    case subscription(view, id) do
      nil ->
        :ignore

      sub ->
        DB.demand(sub)
        if revision <= view.revision, do: {:ok, view, []}, else: update(view, view)
    end
  end

  def handle(_, _), do: :ignore

  defp subscription(view, id) do
    Enum.find_value(view.subscriptions, fn {_, sub} -> if sub.id == id, do: sub end)
  end

  defp update(previous, view) do
    case refresh(view) do
      {:ok, next} -> {:ok, next, diff(previous.rows, next.rows)}
      error -> error
    end
  end

  defp refresh(%{world: world, opts: opts} = view) do
    # Start new subscriptions at a revision taken before reading the viewer.
    # A move during refresh is replayed even when it crosses cell boundaries.
    with {:ok, key} <- Store.object(world, opts[:as]),
         {:ok, _, rev} <- DB.snapshot(world.db, key, fields: [:x, :y]),
         {:ok, window} <- Query.window(world, opts),
         {:ok, subs} <- move(view, [key | window.cells], rev) do
      result = Query.rows(world, opts, window)
      project(%{view | subscriptions: subs, revision: rev}, result)
    else
      error ->
        close(view)
        error
    end
  end

  defp project(view, {:ok, rows}) do
    {:ok, %{view | rows: Map.new(rows, &{{&1.type, &1.id}, &1})}}
  end

  defp project(view, error) do
    close(view)
    error
  end

  defp move(view, selectors, rev) do
    {keep, retired} = Map.split(view.subscriptions, selectors)
    added = Enum.reject(selectors, &Map.has_key?(keep, &1))

    options = [
      since: rev,
      max_pending: Keyword.get(view.opts, :max_pending, 32),
      delivery: :reference
    ]

    case Enum.reduce_while(added, {:ok, %{}}, &subscribe(&1, &2, view.world.db, options)) do
      {:ok, new} ->
        release(retired)
        {:ok, Map.merge(keep, new)}

      error ->
        error
    end
  end

  defp subscribe(selector, {:ok, added}, db, options) do
    case DB.subscribe(db, selector, options) do
      {:ok, sub} ->
        {:cont, {:ok, Map.put(added, selector, sub)}}

      error ->
        release(added)
        {:halt, error}
    end
  end

  defp diff(before, rows) do
    left = for key <- Map.keys(before) -- Map.keys(rows), do: {:left, key}

    changes =
      for {key, row} <- rows, before[key] != row do
        if Map.has_key?(before, key), do: {:changed, key, row}, else: {:entered, row}
      end

    left ++ changes
  end

  def close(view), do: release(view.subscriptions)
  defp release(subs), do: Enum.each(subs, fn {_, sub} -> DB.unsubscribe(sub) end)
end
