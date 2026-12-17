defmodule EntiaWorld.Interaction do
  @moduledoc """
  Contextual actions shared by players and agents. Target checks use the same
  definitions in a menu, simulation and execution. Callbacks must be pure.
  """
  alias EntiaWorld.{Actor, Definition, Engine, Query, World}
  @keys [:target_traits, :target_types, :requires, :range, :check, :label, :icon, :help, :params]

  @doc false
  def compile!(commands, missions) do
    actions =
      for {name, {_, _, opts}} <- commands, targeted?(opts) do
        {{:command, name}, spec!(opts)}
      end

    starts =
      for {name, mod} <- missions,
          function_exported?(mod, :__interaction__, 0),
          opts = mod.__interaction__(),
          targeted?(opts) do
        {{:start, name}, spec!(opts)}
      end

    Map.new(actions ++ starts)
  end

  defp targeted?(opts),
    do:
      Enum.any?(
        [:target_traits, :target_types, :range, :check, :requires],
        &Keyword.has_key?(opts, &1)
      )

  defp spec!(opts) do
    spec = Map.new(Keyword.take(opts, @keys))

    for k <- [:target_traits, :target_types, :requires], value <- Map.get(spec, k, []) do
      Definition.identifier!(value)
    end

    if spec[:range] != nil and not (is_number(spec.range) and spec.range >= 0),
      do: raise(ArgumentError, "invalid interaction range")

    if spec[:check] do
      {module, fun} = spec.check
      Definition.callback!(module, fun, 2)
    end

    spec
  end

  def list(%Actor{world: world} = actor, %Actor{world: world} = target, opts),
    do: list(actor, Actor.address(target), opts)

  def list(actor, {type, _} = address, opts) when is_atom(type) do
    with {:ok, current} <- Actor.reload(actor),
         {:ok, target} <- target(current, address) do
      actions =
        for {{kind, name}, spec} <- Actor.definition(current).interactions,
            :ok == Engine.authorize(current, name, opts[:as]),
            matches?(spec, target) do
          result = check(current, target, kind, spec)
          metadata = Map.take(spec, [:label, :icon, :help, :params, :range])

          Map.merge(metadata, %{
            action: name,
            kind: kind,
            available: result == :ok,
            reason: reason(result)
          })
        end

      {:ok, Enum.sort_by(actions, &{&1.action, &1.kind})}
    end
  end

  def list(_, _, _), do: {:error, :invalid_target}

  defp reason(:ok), do: nil
  defp reason({:error, reason}), do: reason

  @doc false
  def prepare(actor, ctx, params, interactions) when ctx.kind in [:command, :start] do
    case interactions[{ctx.kind, ctx.name}] do
      nil ->
        {:ok, ctx}

      spec ->
        with {:ok, target} <- target(actor, params[:target]),
             true <- matches?(spec, target),
             :ok <- check(actor, target, ctx.kind, spec) do
          {:ok, %{ctx | target: target}}
        else
          false -> {:error, :invalid_target}
          error -> error
        end
    end
  end

  def prepare(_, ctx, _, _), do: {:ok, ctx}

  defp target(actor, {type, id} = address)
       when is_atom(type) and (is_integer(id) or is_binary(id)) do
    with {:ok, target} <- World.get(actor.world, address) do
      if Query.visible?(actor, target), do: {:ok, target}, else: {:error, :not_found}
    end
  end

  defp target(_, _), do: {:error, :invalid_target}

  defp matches?(spec, target) do
    traits = Map.get(spec, :target_traits, [])
    types = Map.get(spec, :target_types, [])

    (types == [] and traits == []) or target.type in types or
      Enum.any?(traits, &Actor.has_trait?(target, &1))
  end

  defp check(%{mission: mission}, _, :start, _) when mission != nil, do: {:error, :mission_active}

  defp check(actor, target, _, spec) do
    missing = Enum.find(Map.get(spec, :requires, []), &(not Actor.has_trait?(actor, &1)))

    cond do
      missing ->
        {:error, {:missing_trait, missing}}

      not within?(actor, target, spec[:range]) ->
        {:error, :out_of_range}

      spec[:check] ->
        {module, fun} = spec.check
        apply(module, fun, [actor, target])

      true ->
        :ok
    end
  end

  defp within?(_, _, nil), do: true
  defp within?(actor, target, range), do: Query.in_range?(actor, target, range)
end
