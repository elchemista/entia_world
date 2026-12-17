defmodule EntiaWorld.Assets do
  @moduledoc """
  Public, renderer-independent metadata. Variants override their parent's artwork
  and creation defaults. The world publishes only presentation data to clients.
  """
  alias EntiaWorld.Definition

  defmacro __using__(_) do
    quote do
      import EntiaWorld.Assets, only: :macros
      Module.register_attribute(__MODULE__, :artwork, accumulate: true)
      Module.register_attribute(__MODULE__, :variants, accumulate: true)
      Module.register_attribute(__MODULE__, :variant_key, [])
    end
  end

  defmacro visual(do: block), do: block
  defmacro presentation(do: block), do: block

  defmacro variant(key, do: block) do
    quote do
      if @variant_key, do: raise(ArgumentError, "variants cannot be nested")
      @variant_key EntiaWorld.Definition.identifier!(unquote(key))
      @variants {@variant_key, true}
      unquote(block)
      @variant_key nil
    end
  end

  defmacro defaults(values) do
    quote do
      unless @variant_key, do: raise(ArgumentError, "defaults require a variant")
      @artwork {@variant_key, {:defaults, Map.new(unquote(values))}}
    end
  end

  for key <- [:sprite, :model, :size, :scale, :opacity, :alt, :label, :icon, :color] do
    defmacro unquote(key)(value) do
      key = unquote(key)

      quote do
        @artwork {@variant_key, {unquote(key), unquote(value)}}
      end
    end
  end

  defmacro anchor(x, y),
    do: quote(do: @artwork({@variant_key, {:anchor, {unquote(x), unquote(y)}}}))

  for key <- [:animation, :sound] do
    defmacro unquote(key)(name, path) do
      key = unquote(key)

      quote do
        @artwork {@variant_key, {unquote(key), unquote(name), unquote(path)}}
      end
    end
  end

  @doc false
  def compile!(mod, fields) do
    entries = Enum.group_by(Definition.list(mod, :artwork), &elem(&1, 0), &elem(&1, 1))
    base = Map.get(entries, nil, [])
    {_, art} = normalize!(base)

    variants =
      for {key, _} <- Definition.unique!(Definition.list(mod, :variants), :variant), into: %{} do
        {defaults, overrides} = normalize!(Map.get(entries, key, []))
        subset = Map.take(fields, Map.keys(defaults))

        case Definition.validate(subset, defaults) do
          :ok ->
            {key, %{defaults: defaults, art: merge(art, overrides)}}

          {:error, problem} ->
            raise ArgumentError, "invalid defaults for #{key}: #{inspect(problem)}"
        end
      end

    %{
      visual: Enum.reject(base, &(elem(&1, 0) in [:label, :icon, :color])),
      art: art,
      variants: variants
    }
  end

  defp normalize!(entries) do
    values = for entry <- entries, do: validate!(entry)
    {defaults, values} = Map.pop(Definition.unique!(values, :asset), :defaults, %{})

    art =
      Enum.reduce(values, %{}, fn
        {:anchor, {x, y}}, acc ->
          Map.put(acc, :anchor, [x, y])

        {{kind, key}, value}, acc ->
          Map.update(acc, kind, %{key => value}, &Map.put(&1, key, value))

        {key, value}, acc ->
          Map.put(acc, key, value)
      end)

    {defaults, art}
  end

  defp merge(base, overrides) do
    Map.merge(base, overrides, fn
      key, left, right when key in [:animation, :sound] -> Map.merge(left, right)
      _, _, value -> value
    end)
  end

  defp validate!({:defaults, _} = pair), do: pair
  defp validate!({key, v} = pair) when key in [:size, :scale] and is_number(v) and v > 0, do: pair
  defp validate!({:opacity, v} = pair) when is_number(v) and v >= 0 and v <= 1, do: pair

  defp validate!({:anchor, {x, y}} = pair)
       when is_number(x) and is_number(y) and x >= 0 and x <= 1 and y >= 0 and y <= 1, do: pair

  defp validate!({k, v} = pair)
       when k in [:label, :alt, :color, :icon] and is_binary(v) and v != "", do: pair

  defp validate!({k, path}) when k in [:sprite, :model], do: {k, path!(path)}
  defp validate!({k, name, path}), do: {{k, Definition.identifier!(name)}, path!(path)}
  defp validate!(entry), do: raise(ArgumentError, "invalid asset #{inspect(entry)}")

  defp path!(path) when is_binary(path) and path != "" do
    uri = URI.parse(path)

    unless source?(uri, path) and not String.contains?(path, ["\\", "\n", "\r"]) and
             ".." not in String.split(URI.decode(uri.path || ""), "/") do
      raise ArgumentError, "expected a local asset or HTTPS URL"
    end

    path
  end

  defp path!(_), do: raise(ArgumentError, "invalid asset path")

  defp source?(%URI{scheme: nil, host: nil}, path), do: not String.starts_with?(path, "//")
  defp source?(%URI{scheme: "https", host: host}, _) when is_binary(host) and host != "", do: true
  defp source?(_, _), do: false

  @doc false
  def manifest(actors, items) do
    types =
      Map.new(actors, fn {type, module} ->
        spec = module.__actor__()
        variants = Map.new(spec.variants, fn {key, v} -> {key, v.art} end)
        {type, Map.put(spec.art, :variants, variants)}
      end)

    data = %{actors: types, items: Map.new(items, fn {key, item} -> {key, item.art} end)}
    version(data)
  end

  @doc false
  def version(data) do
    version = :crypto.hash(:sha256, :erlang.term_to_binary(data, [:deterministic]))
    Map.put(data, :version, Base.encode16(version, case: :lower))
  end
end
