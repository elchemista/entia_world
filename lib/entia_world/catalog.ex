defmodule EntiaWorld.Catalog do
  @moduledoc """
  Ordered, world-scoped content keyed by stable strings. A content module can use
  `use EntiaWorld.Catalog, kind: :spell, pack: Magic, key: "frost"`.
  Only worlds declaring `catalog :spell, discover: Magic` opt into that pack.
  """

  alias EntiaWorld.{Content, Definition}

  defmacro __using__(opts) do
    module = __CALLER__.module

    quote do
      defimpl EntiaWorld.Content, for: unquote(module) do
        @options unquote(opts)
        def declaration(_) do
          {Keyword.fetch!(@options, :kind), Keyword.fetch!(@options, :pack),
           Keyword.fetch!(@options, :key), unquote(module), Keyword.get(@options, :order, 100)}
        end
      end
    end
  end

  @doc false
  def compile!(mod) do
    kinds = Definition.unique!(Definition.list(mod, :catalogs), :catalog)
    entries = Definition.list(mod, :entries)

    for {kind, _, _, _} <- entries,
        not Map.has_key?(kinds, kind),
        do: raise(ArgumentError, "undeclared catalog #{kind}")

    Map.new(kinds, fn {kind, opts} ->
      pack = Keyword.validate!(opts, [:discover])[:discover]
      rows = for {^kind, key, module, order} <- entries, do: {key, module, order}
      {Definition.identifier!(kind), {pack, index!(rows)}}
    end)
  end

  defp index!(rows) do
    entries =
      for {key, module, order} <- rows do
        unless is_binary(key) and key != "" and is_atom(module) and is_integer(order),
          do: raise(ArgumentError, "invalid catalog entry #{inspect(key)}")

        {key, %{key: key, module: module, order: order}}
      end

    Definition.unique!(entries, :entry)
  end

  @doc false
  def open(spec) do
    packs = for {kind, {pack, _}} <- spec.catalogs, pack != nil, do: {kind, pack}
    build(spec, if(packs == [], do: [], else: discovered(Content, packs)))
  rescue
    error in ArgumentError -> {:error, {:invalid_catalog, Exception.message(error)}}
  end

  # Mix consolidates protocols for releases. During development a reloader
  # can expose an unconsolidated protocol while modules are being rebuilt.
  defp implementations(protocol) do
    if Protocol.consolidated?(protocol) do
      {:consolidated, modules} = protocol.__protocol__(:impls)
      modules
    else
      Protocol.extract_impls(protocol, :code.get_path())
    end
  end

  defp discovered(protocol, packs) do
    modules = implementations(protocol)

    for mod <- modules,
        {kind, pack, key, module, order} = protocol.declaration(%{__struct__: mod}),
        {kind, pack} in packs,
        do: {kind, key, module, order}
  end

  defp build(%{catalogs: kinds}, _) when map_size(kinds) == 0, do: {:ok, nil}

  defp build(spec, extra) do
    catalogs =
      for {kind, {_, entries}} <- spec.catalogs do
        additions = for {^kind, key, module, order} <- extra, do: {key, module, order}
        index = Definition.unique!(Map.to_list(entries) ++ Map.to_list(index!(additions)), :entry)
        ordered = Enum.sort_by(Map.values(index), &{&1.order, &1.key})
        [{{:catalog, kind}, ordered} | Enum.map(ordered, &{{:entry, kind, &1.key}, &1.module})]
      end

    table = :ets.new(__MODULE__, [:protected, :compressed, read_concurrency: true])
    :ets.insert(table, List.flatten(catalogs))
    {:ok, table}
  end

  def list(%{catalog: nil}, _), do: []
  def list(world, kind), do: :ets.lookup_element(world.catalog, {:catalog, kind}, 2, [])

  def fetch(%{catalog: nil}, _, _), do: :error

  def fetch(world, kind, key) do
    case :ets.lookup(world.catalog, {:entry, kind, key}) do
      [{_, module}] -> {:ok, module}
      [] -> :error
    end
  end
end
