defmodule EntiaWorld.Inventory do
  @moduledoc """
  Optional ability. Counts, equipped keys and expiration times are private state.
  Equipment moves out of the bag. Drinking the same potion refreshes its deadline.
  """
  use EntiaWorld.Ability
  alias EntiaWorld.{Effect, World}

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
      check(state[:active_items], items, &active?/2)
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

  def handle_command(action, %{item: key}, ctx) do
    with {:ok, item} <- lookup(ctx, key),
         {:ok, ctx} <- take(ctx, key),
         :ok <- applicable(item, ctx) do
      apply_item(action, item, ctx)
    end
  end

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

  defp apply_item(:equip, %{slot: slot, key: key}, ctx) when not is_nil(slot) do
    previous = ctx.state.equipment[slot]
    ctx = if previous, do: give(ctx, previous), else: ctx
    set(ctx, :equipment, Map.put(ctx.state.equipment, slot, key))
  end

  defp apply_item(:use_item, %{slot: nil, duration: 0} = item, ctx) do
    item.modifiers
    |> Enum.uniq_by(&elem(&1, 0))
    |> Enum.reduce(ctx, fn {key, _, _}, ctx ->
      set(ctx, key, Effect.modify([item], key, ctx.state[key]))
    end)
  end

  defp apply_item(:use_item, %{slot: nil} = item, ctx) do
    due = ctx.now + item.duration

    ctx
    |> set(:active_items, Map.put(ctx.state.active_items, item.key, due))
    |> schedule(:ew_expire_item, at: due, payload: %{item: item.key, due: due})
  end

  defp apply_item(_, _, _), do: {:error, :wrong_item_kind}

  @doc "Grant one item within a transition. The inventory law verifies the key on commit."
  def give(ctx, key), do: set(ctx, :inventory, Map.update(ctx.state.inventory, key, 1, &(&1 + 1)))

  defp take(ctx, key) do
    bag = ctx.state.inventory

    case Map.get(bag, key, 0) do
      0 -> {:error, :out_of_stock}
      1 -> {:ok, set(ctx, :inventory, Map.delete(bag, key))}
      count -> {:ok, set(ctx, :inventory, Map.put(bag, key, count - 1))}
    end
  end

  @doc false
  def expire(%{item: key, due: due}, %{state: %{active_items: active}} = ctx) do
    if active[key] == due and due <= ctx.now,
      do: set(ctx, :active_items, Map.delete(active, key)),
      else: ctx
  end

  def expire(_, ctx), do: ctx

  @doc false
  def modifiers(%{state: %{equipment: equipment, active_items: active}} = ctx, abilities)
      when is_map_key(abilities, __MODULE__) do
    items = World.definition(ctx.world).items
    equipped = for {_, key} <- Enum.sort(equipment), do: key
    timed = for {key, due} <- Enum.sort(active), due > ctx.now, do: key
    Enum.map(equipped ++ timed, &Map.fetch!(items, &1))
  end

  def modifiers(_, _), do: []
end
