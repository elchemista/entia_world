defmodule EntiaWorld.Inventory do
  @moduledoc """
  Optional ability. Counts, equipped keys and expiration times are private state.
  Equipment moves out of the bag. Drinking the same potion refreshes its deadline.

  Games with an activation journal can use consume/4 on an external stack
  inside a transaction. The journal schedules expiration. Set active_format
  to :iso8601 for JSON records, or :external if only the journal tracks time.
  """
  use EntiaWorld.Ability
  alias EntiaWorld.{Actor, Effect, Transition, World}

  field :inventory, :map, default: %{}, public: false
  field :equipment, :map, default: %{}, public: false
  field :active_items, :map, default: %{}, public: false

  command :use_item, params: [item: :atom]
  command :equip, params: [item: :atom]
  command :unequip, params: [slot: :atom]

  law __MODULE__

  def validate(ctx, _) do
    items = World.definition(ctx.world).items
    state = ctx.state

    with :ok <- check(state[:inventory], items, &count?/2),
         :ok <- check(state[:equipment], items, &equipment?/2, true) do
      check(active(state, Actor.definition(ctx).abilities, items), items, &active?/2)
    end
  end

  defp count?(_, count), do: is_integer(count) and count > 0
  defp equipment?(%{slot: slot}, key), do: not is_nil(slot) and key == slot
  defp active?(item, due), do: item.duration > 0 and is_integer(due)

  defp check(values, items, valid?, reverse \\ false)

  defp check(values, items, valid?, reverse) when is_map(values) do
    Enum.find_value(values, :ok, fn {k, v} ->
      {key, value} = if reverse, do: {v, k}, else: {k, v}
      unless items[key] && valid?.(items[key], value), do: {:error, :invalid_inventory}
    end)
  end

  defp check(_, _, _, _), do: {:error, :invalid_inventory}

  def handle_command(:unequip, %{slot: slot}, ctx) do
    case Map.pop(ctx.state.equipment, slot) do
      {nil, _} -> {:error, :empty_slot}
      {item, remaining} -> ctx |> set(:equipment, remaining) |> give(item)
    end
  end

  def handle_command(:use_item, %{item: key}, ctx) do
    bag = ctx.state.inventory
    at = DateTime.from_unix!(ctx.now, :millisecond)

    with {:ok, ctx, left, due} <- consume(ctx, key, Map.get(bag, key, 0), at) do
      ctx = set(ctx, :inventory, balance(bag, key, left))
      time = DateTime.to_unix(due, :millisecond)

      if time > ctx.now, do: expire_later(ctx, key, time, format(ctx.opts)), else: ctx
    end
  end

  def handle_command(:equip, %{item: key}, ctx) do
    bag = ctx.state.inventory

    with {:ok, item} <- lookup(ctx, key),
         {:ok, left} <- withdraw(Map.get(bag, key, 0), 1),
         :ok <- applicable(item, ctx),
         slot when not is_nil(slot) <- item.slot do
      ctx = set(ctx, :inventory, balance(bag, key, left))
      previous = ctx.state.equipment[slot]
      ctx = if previous, do: give(ctx, previous), else: ctx
      set(ctx, :equipment, Map.put(ctx.state.equipment, slot, key))
    else
      nil -> {:error, :wrong_item_kind}
      error -> error
    end
  end

  defp expire_later(ctx, _, _, :external), do: ctx

  defp expire_later(ctx, key, time, format) do
    item = if format == :iso8601, do: Atom.to_string(key), else: key
    schedule(ctx, :ew_expire_item, at: time, payload: %{item: item, due: time})
  end

  @doc "Subtract from an owned stack without allowing negative balances."
  @spec withdraw(integer(), pos_integer()) :: {:ok, non_neg_integer()} | {:error, :out_of_stock}
  def withdraw(count, amount)
      when is_integer(count) and is_integer(amount) and amount > 0 and count >= amount,
      do: {:ok, count - amount}

  def withdraw(_, _), do: {:error, :out_of_stock}

  @doc """
  Use one unit from a record-backed stack, keeping the journal's clock precision.
  The caller persists the returned balance and deadline in the same transaction.
  """
  @spec consume(Transition.t(), atom(), integer(), DateTime.t()) ::
          {:ok, Transition.t(), non_neg_integer(), DateTime.t()} | {:error, atom()}
  def consume(ctx, key, quantity, at) do
    with {:ok, item} <- lookup(ctx, key),
         {:ok, left} <- withdraw(quantity, 1),
         :ok <- applicable(item, ctx),
         nil <- item.slot do
      due = DateTime.add(at, item.duration, :millisecond)

      next =
        case {item.duration, format(Actor.definition(ctx).abilities)} do
          {0, _} -> instant_effect(item, ctx)
          {_, :external} -> ctx
          {_, :iso8601} -> activate(ctx, Atom.to_string(key), DateTime.to_iso8601(due))
          _ -> activate(ctx, key, DateTime.to_unix(due, :millisecond))
        end

      {:ok, next, left, due}
    else
      {:error, _} = error -> error
      _slot -> {:error, :wrong_item_kind}
    end
  end

  defp activate(ctx, key, time),
    do: set(ctx, :active_items, Map.put(ctx.state.active_items, key, time))

  defp lookup(ctx, key) do
    case World.definition(ctx.world).items[key] do
      nil -> {:error, :unknown_item}
      item -> {:ok, item}
    end
  end

  defp applicable(item, ctx) do
    if Enum.all?(item.modifiers, fn {key, _, _} -> is_number(ctx.state[key]) end),
      do: :ok,
      else: {:error, :missing_metric}
  end

  defp instant_effect(item, ctx) do
    item.modifiers
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.reduce(ctx, fn {key, _, _}, ctx ->
      set(ctx, key, Effect.modify([item], key, ctx.state[key]))
    end)
  end

  @doc "Grant one item within a transition. The inventory law verifies the key on commit."
  def give(ctx, key), do: set(ctx, :inventory, Map.update(ctx.state.inventory, key, 1, &(&1 + 1)))

  @doc "Replace a stack count, dropping exhausted entries."
  @spec balance(map(), term(), non_neg_integer()) :: map()
  def balance(bag, key, 0), do: Map.delete(bag, key)
  def balance(bag, key, count) when is_integer(count) and count > 0, do: Map.put(bag, key, count)

  @doc "Ignore obsolete or premature expirations, including renewed journal entries."
  def expire(%{item: key, due: %DateTime{} = due}, %{state: %{active_items: active}} = ctx) do
    with %DateTime{} = current <- instant(active[key]),
         :eq <- DateTime.compare(current, due),
         true <- DateTime.to_unix(due, :millisecond) <= ctx.now do
      set(ctx, :active_items, Map.delete(active, key))
    else
      _ -> ctx
    end
  end

  def expire(%{item: key, due: due}, %{state: %{active_items: active}} = ctx)
      when is_integer(due) do
    current = if is_binary(key), do: milliseconds(active[key]), else: active[key]

    if current == due and due <= ctx.now,
      do: set(ctx, :active_items, Map.delete(active, key)),
      else: ctx
  end

  def expire(_, ctx), do: ctx

  @doc "Read active keys from an ISO 8601 record at an exact point in time."
  @spec active_keys(map(), DateTime.t()) :: [String.t()]
  def active_keys(active, at) do
    for {key, time} <- active, due = instant(time), DateTime.after?(due, at), do: key
  end

  defp instant(%DateTime{} = value), do: value

  defp instant(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> dt
      _ -> nil
    end
  end

  defp instant(_), do: nil

  defp milliseconds(value) do
    if due = instant(value), do: DateTime.to_unix(due, :millisecond)
  end

  defp format(opts) when is_list(opts), do: Keyword.get(opts, :active_format, :milliseconds)
  defp format(abilities), do: format(abilities[__MODULE__] || [])

  defp active(%{active_items: values}, abilities, items) do
    if is_map(values) and values != %{} and format(abilities) == :iso8601 do
      for {key, _} <- items,
          due = milliseconds(values[Atom.to_string(key)]),
          into: %{},
          do: {key, due}
    else
      values
    end
  end

  @doc false
  def modifiers(%{state: %{equipment: equipment}} = ctx, abilities)
      when is_map_key(abilities, __MODULE__) do
    items = World.definition(ctx.world).items
    active = active(ctx.state, abilities, items)
    equipped = for {_, key} <- Enum.sort(equipment), do: key
    timed = for {key, due} <- Enum.sort(active), due > ctx.now, do: key
    Enum.map(equipped ++ timed, &Map.fetch!(items, &1))
  end

  def modifiers(_, _), do: []
end
