defmodule EntiaWorld.Families do
  @moduledoc """
  Trees of objects placed on a grid, of which only the visited ones are awake.

  A family is a root and everything attached to it, directly or not: a house
  with its rooms and furniture, a caravan, a star with its planets. Of every family the projection
  remembers where it is, how far it reaches and who belongs to it. The bodies
  stay in EntiaDB until somebody asks for them: `bodies/2` wakes their families,
  and a family nobody reads for `:idle` milliseconds goes back to sleep. A world
  costs memory where something happens, not for its size.

  A commit recomputes only the families it touched. Reading an awake family, or
  the place of any family, calls no process.

  Objects of `:type` are bodies. Any other object in the selector, such as the
  world or its regions, belongs to the frame: shared data that places the
  families. A frame change recomputes all of them, so keep volatile fields out.

  `handle_change/2` receives the identities a commit touched. `:moved` lists
  the bodies whose compact form differs. `:frame` holds the frames before and
  after, `nil` when it did not change. After a lost delivery the lists are
  empty and the frame is given: treat everything as changed.

  The callback module is pure. It turns rows into bodies, names the parent of
  a body and computes the rows and envelope of one family:

      defmodule Village do
        @behaviour EntiaWorld.Families
        def frame(_id, _objects, _roots, _previous), do: {%{scale: 1}, []}
        def body(id, row), do: %{id: id, x: row["x"], y: row["y"], parent: row["parent"]}
        def parent(body), do: body.parent
        def family(root, members, _), do: %{at: {root.x, root.y}, radius: length(members), rows: []}
      end

      {:ok, _} = EntiaWorld.Families.start_link(name: :village, module: Village, arg: 1,
        db: db, selector: {:type, :building}, type: :building, cell_size: 32)

  The first reader builds the projection. `sync/1` waits for every commit made
  before the call, for a writer that reads back its own change.
  """
  use GenServer
  alias EntiaDB, as: DB
  alias EntiaWorld.{CellView, Spatial}

  @type id :: EntiaDB.key()
  @type body :: term()
  @type frame :: term()
  @typedoc """
  `:rows` are kept for every family: they must be few and small. `:awake` rows
  exist only while the family is awake. `:pinned` keeps it awake for good, for
  bodies that act at a distance.
  """
  @type family :: %{
          required(:at) => Spatial.point(),
          required(:radius) => number(),
          required(:rows) => [{term(), term()}],
          optional(:awake) => [{term(), term()}],
          optional(:pinned) => boolean()
        }
  @type view :: %{
          owner: pid(),
          table: :ets.tid(),
          memo: :ets.tid(),
          used: :ets.tid(),
          cells: Spatial.t()
        }
  @type change :: %{
          bodies: [id()],
          moved: [id()],
          objects: [EntiaDB.identity()],
          frame: {frame() | nil, frame()} | nil
        }

  @doc "Compute the shared frame and its public rows from the other objects and the roots."
  @callback frame(arg :: term(), [{EntiaDB.identity(), map()}], roots :: [body()], frame() | nil) ::
              {frame(), [{term(), term()}]}
  @doc "Keep only what the geometry needs. `nil` hides the object."
  @callback body(id(), map()) :: body() | nil
  @callback parent(body()) :: id() | nil
  @callback family(root :: body(), members :: [body()], frame()) :: family()
  @doc "Labels to find bodies by, see `tagged/2`. Kept for every family: label the few that matter."
  @callback tags(body()) :: [term()]
  @doc "Whether replacing a body (`nil` when absent) alters the frame. Default: never."
  @callback frame?(before :: body() | nil, body() | nil, frame()) :: boolean()
  @doc "Runs in the projection process, after the rows are visible. Must return quickly."
  @callback handle_change(arg :: term(), change()) :: term()
  @optional_callbacks tags: 1, frame?: 3, handle_change: 2

  @doc """
  Start a projection linked to the caller. Options: `:name`, `:module`, `:arg`,
  `:db`, `:selector`, `:type`, `:cell_size`, `:idle` (default one minute), and
  `:cells`, a `{module, scope}` pair of `EntiaWorld.CellView` whose open cells are
  refreshed.
  """
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: via(opts[:name]), hibernate_after: 5_000)
  end

  @doc "Process name of a projection."
  @spec via(term()) :: GenServer.name()
  def via(name), do: {:via, Registry, {EntiaWorld.Registry, {__MODULE__, name}}}

  @doc "Read handles, or `nil` when the projection is not running."
  @spec lookup(term()) :: view() | nil
  def lookup(name) do
    # Every read starts here: a persistent term costs no copy and no lock.
    :persistent_term.get({__MODULE__, name}, nil)
  end

  @doc "Whether the projection has been built."
  @spec ready?(term()) :: boolean()
  def ready?(name) do
    view = lookup(name)
    view != nil and built?(view)
  end

  @doc "Whether the rows behind these handles have been built and still exist."
  @spec built?(view()) :: boolean()
  def built?(view) do
    get(view, :revision) != nil
  rescue
    ArgumentError -> false
  end

  @doc "Build the projection if no reader did before."
  @spec prepare(term()) :: :ok
  def prepare(name) do
    if ready?(name), do: :ok, else: GenServer.call(via(name), :prepare, :infinity)
  end

  @doc "Wait until every earlier commit is visible. Returns at once if not running."
  @spec sync(term()) :: :ok
  def sync(name) do
    GenServer.call(via(name), :sync, :infinity)
  catch
    :exit, _ -> :ok
  end

  @doc "Read one row published by the callback module or by the projection."
  @spec get(view(), term(), term()) :: term()
  def get(%{table: table}, key, default \\ nil), do: :ets.lookup_element(table, key, 2, default)

  @doc "Compact bodies by identity, waking their families. Unknown identities are missing."
  @spec bodies(view(), [id()]) :: %{id() => body()}
  def bodies(view, ids) do
    roots = for id <- ids, root = root(view, id), uniq: true, do: root
    asleep = Enum.reject(roots, &awake?(view, &1))
    if asleep != [], do: GenServer.call(view.owner, {:wake, asleep}, :infinity)
    Enum.each(roots, &use_family(view, &1))
    for id <- ids, body = get(view, {:body, id}), into: %{}, do: {id, body}
  end

  @doc "Whether the bodies of a family are in memory."
  @spec awake?(view(), id()) :: boolean()
  def awake?(view, root), do: get(view, {:awake, root}) != nil

  # Remember readers coarsely: a write per read would cost more than the read.
  @touch_ms 1_000

  defp use_family(%{used: used}, root) do
    now = now()

    if now - :ets.lookup_element(used, root, 2, now - @touch_ms) >= @touch_ms,
      do: :ets.insert(used, {root, now})
  end

  defp now, do: System.monotonic_time(:millisecond)

  @doc "Root of the family an identity belongs to."
  @spec root(view(), id()) :: id() | nil
  def root(view, id), do: get(view, {:root, id})

  @doc "Identities in the family of a member, root first."
  @spec members(view(), id()) :: [id()] | nil
  def members(view, id) do
    with root when root != nil <- root(view, id), do: get(view, {:members, root})
  end

  @doc "Bodies carrying a tag, ordered by identity."
  @spec tagged(view(), term()) :: [id()]
  def tagged(%{table: table}, tag),
    do: :ets.select(table, [{{{:tag, tag, :"$1"}, :_}, [], [:"$1"]}])

  @doc "Roots of the families that may be visible in a cell."
  @spec candidates(view(), String.t()) :: [id()]
  def candidates(view, cell), do: Spatial.candidates(view.cells, cell)

  @doc "Share a value derived from the projection until the next change of any body."
  @spec memo(view(), term(), (-> value)) :: value when value: var
  def memo(%{table: table, memo: memo}, key, fun) do
    # Read the generation first: a value computed across a change is discarded.
    key = {:ets.lookup_element(table, :generation, 2, 0), key}

    case :ets.lookup(memo, key) do
      [{_, value}] ->
        value

      [] ->
        value = fun.()
        :ets.insert(memo, {key, value})
        value
    end
  end

  @idle 60_000
  # Families placed together: their bodies share the heap.
  @batch 100

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    module = Code.ensure_loaded!(Keyword.fetch!(opts, :module))

    view = %{
      owner: self(),
      cells: Spatial.new(Keyword.fetch!(opts, :cell_size)),
      # Ordered, so tags are found by prefix.
      table:
        :ets.new(__MODULE__, [:ordered_set, :protected, :compressed, read_concurrency: true]),
      memo: :ets.new(__MODULE__, [:set, :public, read_concurrency: true]),
      used: :ets.new(__MODULE__, [:set, :public, write_concurrency: true])
    }

    :persistent_term.put({__MODULE__, opts[:name]}, view)
    idle = opts[:idle] || @idle
    Process.send_after(self(), :rest, idle)

    {:ok,
     %{
       module: module,
       arg: opts[:arg],
       name: opts[:name],
       db: Keyword.fetch!(opts, :db),
       selector: Keyword.fetch!(opts, :selector),
       type: to_string(Keyword.fetch!(opts, :type)),
       idle: idle,
       sub: nil,
       view: view,
       observers: opts[:cells],
       # {missing parent, root} of families whose parent has not been committed.
       orphans: :ets.new(:orphans, [:ordered_set, :private]),
       frame: nil,
       tags?: function_exported?(module, :tags, 1),
       frame?: function_exported?(module, :frame?, 3),
       notify?: function_exported?(module, :handle_change, 2)
     }}
  end

  @impl true
  def handle_call(:prepare, _, s) do
    if built?(s.view), do: {:reply, :ok, s}, else: {:reply, :ok, rebuild(s)}
  end

  def handle_call(:sync, _, %{sub: nil} = s), do: {:reply, :ok, s}

  def handle_call(:sync, _, s) do
    tag = make_ref()

    case DB.mark(s.sub, tag) do
      :ok -> {:reply, :ok, s |> collect(%{}, tag) |> apply_notices()}
      {:error, _} -> {:reply, :ok, rebuild(s)}
    end
  end

  def handle_call({:wake, roots}, _, s) do
    ids = for root <- roots, not awake?(s.view, root), id <- members(s.view, root) || [], do: id
    bodies = read(s, ids)

    for {root, members} <- Enum.group_by(Map.keys(bodies), &root(s.view, &1)),
        is_map_key(bodies, root),
        do: wake(s, root, family(s, root, members, bodies), bodies)

    {:reply, :ok, s}
  end

  @impl true
  def handle_info({:delta, id, _, changes}, %{sub: %{id: id}} = s) do
    DB.demand(s.sub)
    {:noreply, s |> collect(notices(%{}, changes), nil) |> apply_notices()}
  end

  def handle_info({:resync_required, id}, %{sub: %{id: id}} = s), do: {:noreply, rebuild(s)}

  def handle_info(:rest, s) do
    limit = now() - s.idle

    for [root] <- :ets.match(s.view.table, {{:awake, :"$1"}, :idle}),
        :ets.lookup_element(s.view.used, root, 2, limit) <= limit,
        do: rest(s.view, root)

    :ets.select_delete(s.view.used, [{{:_, :"$1"}, [{:"=<", :"$1", limit}], [true]}])
    Process.send_after(self(), :rest, div(s.idle, 2))
    {:noreply, s}
  end

  def handle_info({:EXIT, _, reason}, s), do: {:stop, reason, s}
  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_, s) do
    # A replacement may already have published its own handles.
    if lookup(s.name) == s.view, do: :persistent_term.erase({__MODULE__, s.name})
    :ok
  end

  # An exit can mean a change of group. The object can still be in the
  # database, so remember the last membership change for each identity.
  defp notices(previous, changes) do
    Enum.reduce(changes, previous, fn change, acc ->
      Map.put(acc, elem(change, 1), elem(change, 0))
    end)
  end

  # A burst of commits costs one pass over the families it touched. With a tag,
  # wait for the mark that follows every earlier commit.
  defp collect(%{sub: %{id: id}} = s, ids, tag) do
    receive do
      {:delta, ^id, _, changes} ->
        DB.demand(s.sub)
        collect(s, notices(ids, changes), tag)

      {:resync_required, ^id} ->
        {s, :lost}

      {:cache_sync, ^id, _, ^tag} when tag != nil ->
        {s, ids}
    after
      if(tag, do: :infinity, else: 0) -> {s, ids}
    end
  end

  defp apply_notices({s, :lost}), do: rebuild(s)
  defp apply_notices({s, changes}) when map_size(changes) == 0, do: s
  defp apply_notices({s, changes}), do: update(s, changes)

  # ---- Changes ---------------------------------------------------------------

  defp update(%{type: type} = s, changes) do
    {members, objects} = Enum.split_with(Map.keys(changes), &match?({:object, ^type, _}, &1))
    ids = for {_, _, id} <- members, do: id
    bodies = read(s, for({_, _, id} = key <- members, changes[key] != :exit, do: id))
    moved = Enum.reject(ids, &same?(s.view, &1, bodies[&1]))
    change = %{bodies: ids, moved: moved, objects: objects, frame: nil}

    if objects != [] or (s.frame? and Enum.any?(moved, &frame?(s, &1, bodies[&1]))) do
      rebuild(s, change)
    else
      # Data the geometry ignores still shows in the cells of its family.
      areas = Enum.flat_map(ids, &areas(s.view, &1))
      publish(s, areas ++ regroup(s, moved, bodies), change)
    end
  end

  # A sleeping body left only a digest behind: enough to tell that it changed.
  defp same?(_, _, nil), do: false

  defp same?(%{table: table}, id, body),
    do: digest(body) == :ets.lookup_element(table, {:root, id}, 3, nil)

  defp digest(body), do: :erlang.phash2(body, 4_294_967_296)

  defp frame?(s, id, body) do
    before = get(s.view, {:body, id})

    (is_nil(before) and :ets.lookup_element(s.view.table, {:root, id}, 4, false)) or
      s.module.frame?(before, body, s.frame)
  end

  defp areas(view, id) do
    with root when root != nil <- root(view, id),
         area when area != nil <- Spatial.area(view.cells, root) do
      [area]
    else
      _ -> []
    end
  end

  # Bodies are read again rather than taken from the delta: whatever is newer
  # will be announced too, and applying it twice changes nothing.
  defp read(_, []), do: %{}

  defp read(s, ids) do
    {:ok, rows, _} = DB.fetch(s.db, s.type, ids)
    for {id, _, row} <- rows, body = s.module.body(id, row), into: %{}, do: {id, body}
  end

  defp regroup(_, [], _), do: []

  defp regroup(s, moved, bodies) do
    {ids, bodies, stale} = gather(s, moved, MapSet.new(), bodies, MapSet.new())
    place(s, ids, bodies, stale)
  end

  # Everybody whose family may differ: the families the bodies were in, those
  # they join, and the orphans that were waiting for them.
  defp gather(_, [], seen, bodies, stale), do: {seen, bodies, stale}

  defp gather(s, ids, seen, bodies, stale) do
    seen = Enum.into(ids, seen)

    roots =
      for id <- ids,
          relative <- [id, parent(s, bodies[id])],
          relative != nil,
          root <- [root(s.view, relative) | waiting(s, relative)],
          root != nil and root not in stale,
          uniq: true,
          do: root

    next =
      for root <- roots, id <- members(s.view, root) || [], id not in seen, uniq: true, do: id

    gather(s, next, seen, Map.merge(bodies, read(s, next)), Enum.into(roots, stale))
  end

  defp waiting(s, id), do: :ets.select(s.orphans, [{{{id, :"$1"}}, [], [:"$1"]}])

  defp parent(_, nil), do: nil
  defp parent(s, body), do: s.module.parent(body)

  # Assign bodies to their current roots and recompute exactly those families.
  defp place(s, ids, bodies, stale) do
    groups = ids |> Enum.filter(&is_map_key(bodies, &1)) |> by_root(links(s, bodies))
    gone = Enum.reject(ids, &is_map_key(bodies, &1))
    settle(s, groups, gone, stale, fn _ -> bodies end)
  end

  # `fetch` gives the bodies of the families about to be placed, a batch at a time.
  defp settle(s, groups, gone, stale, fetch) do
    before = Enum.flat_map(stale, &keys(s.view, &1))

    added =
      groups
      |> Stream.chunk_every(@batch)
      |> Enum.flat_map(fn batch ->
        bodies = fetch.(for {_, members} <- batch, id <- members, do: id)

        Enum.flat_map(batch, fn {root, members} ->
          put_family(s, root, family(s, root, members, bodies), bodies)
        end)
      end)

    removed =
      for root <- stale, not is_map_key(groups, root), area <- drop_family(s, root), do: area

    gone = for id <- gone, do: {:root, id}
    # A body can leave one family for another: delete only what nobody wrote.
    kept = for {root, _} <- groups, key <- keys(s.view, root), into: MapSet.new(), do: key
    for key <- before ++ gone, key not in kept, do: :ets.delete(s.view.table, key)
    added ++ removed
  end

  defp links(s, bodies), do: Map.new(bodies, fn {id, body} -> {id, parent(s, body)} end)
  defp by_root(ids, links), do: Enum.group_by(ids, &find_root(&1, links, []))

  defp keys(view, root), do: get(view, {:keys, root}, []) ++ get(view, {:awake_keys, root}, [])

  # A missing parent, or a cycle the domain failed to reject, makes a root.
  defp find_root(id, links, seen) do
    parent = links[id]

    if is_nil(parent) or id in seen or not is_map_key(links, parent),
      do: id,
      else: find_root(parent, links, [id | seen])
  end

  defp family(s, root, ids, bodies) do
    ids = [root | ids |> List.delete(root) |> Enum.sort()]
    members = Enum.map(ids, &Map.fetch!(bodies, &1))
    family = s.module.family(hd(members), members, s.frame)

    tags =
      if s.tags?,
        do:
          for(
            {id, body} <- Enum.zip(ids, members),
            tag <- s.module.tags(body),
            do: {{:tag, tag, id}, []}
          ),
        else: []

    family |> Map.put(:ids, ids) |> Map.update!(:rows, &(&1 ++ tags))
  end

  defp put_family(%{view: %{table: table} = view} = s, root, family, bodies) do
    keys = for {key, _} <- family.rows, do: key

    members =
      for id <- family.ids do
        body = bodies[id]
        # Sleeping families keep one flag for a body whose removal changes the frame.
        affects_frame = s.frame? and s.module.frame?(body, nil, s.frame)
        {{:root, id}, root, digest(body), affects_frame}
      end

    rows = [{{:members, root}, family.ids}, {{:keys, root}, keys} | family.rows ++ members]
    :ets.insert(table, rows)
    :ets.match_delete(s.orphans, {{:_, root}})
    if parent = parent(s, bodies[root]), do: :ets.insert(s.orphans, {{parent, root}})
    if family[:pinned] || awake?(view, root), do: wake(s, root, family, bodies)
    Spatial.put(view.cells, root, family.at, family.radius)
  end

  defp drop_family(%{view: %{table: table} = view} = s, root) do
    for key <- [:awake, :awake_keys, :keys, :members], do: :ets.delete(table, {key, root})
    :ets.match_delete(s.orphans, {{:_, root}})
    Spatial.delete(view.cells, root)
  end

  # ---- Awake families --------------------------------------------------------

  defp wake(%{view: %{table: table} = view}, root, family, bodies) do
    rows = for(id <- family.ids, do: {{:body, id}, bodies[id]}) ++ Map.get(family, :awake, [])
    keys = for {key, _} <- rows, do: key
    state = if family[:pinned], do: :pinned, else: :idle
    :ets.insert(table, [{{:awake_keys, root}, keys}, {{:awake, root}, state} | rows])
    use_family(view, root)
  end

  defp rest(%{table: table} = view, root) do
    # The mark goes first: a reader that misses it wakes the family again.
    :ets.delete(table, {:awake, root})
    Enum.each(get(view, {:awake_keys, root}, []), &:ets.delete(table, &1))
    :ets.delete(table, {:awake_keys, root})
  end

  # ---- Full pass -------------------------------------------------------------

  defp rebuild(s, change \\ %{bodies: [], moved: [], objects: []}) do
    if s.sub, do: DB.unsubscribe(s.sub)
    {s, others, refs} = load(s)
    # The world never stands in this heap at once: first who belongs to whom, then
    # the bodies of a few families at a time, read again from the engine.
    links = for {id, ref} <- refs, body = body(s, id, ref), into: %{}, do: {id, parent(s, body)}
    groups = links |> Map.keys() |> by_root(links)
    roots = for {id, _} <- groups, do: body(s, id, refs[id])
    {frame, rows} = s.module.frame(s.arg, others, roots, s.frame)
    previous = s.frame
    s = %{s | frame: frame}
    replace_frame(s.view, rows)
    stale = s.view.table |> :ets.match({{:members, :"$1"}, :_}) |> List.flatten()
    known = s.view.table |> :ets.match({{:root, :"$1"}, :_, :_, :_}) |> List.flatten()
    :ets.delete_all_objects(s.orphans)
    gone = Enum.reject(known, &is_map_key(links, &1))
    fetch = fn ids -> Map.new(ids, &{&1, body(s, &1, refs[&1])}) end
    areas = settle(s, groups, gone, stale, fetch)
    s = publish(s, areas, Map.put(change, :frame, {previous, frame}))
    # The whole world passed through this heap.
    :erlang.garbage_collect()
    s
  end

  defp replace_frame(%{table: table} = view, rows) do
    keys = for {key, _} <- rows, do: key
    old = get(view, :frame_keys, [])
    :ets.insert(table, [{:frame_keys, keys} | rows])
    Enum.each(old -- keys, &:ets.delete(table, &1))
  end

  # Subscribe from the revision of the snapshot. If the history no longer holds
  # it, somebody committed a lot meanwhile: read again.
  defp load(%{type: type} = s) do
    {:ok, rows, revision} = DB.snapshot(s.db, s.selector, delivery: :reference)
    options = [since: revision, delivery: :reference, max_pending: 1_024]

    case DB.subscribe(s.db, s.selector, options) do
      {:ok, sub} ->
        {members, others} = Enum.split_with(rows, &match?({{:object, ^type, _}, _}, &1))
        others = for {key, ref} <- others, do: {key, DB.Ref.to_map(ref)}

        {%{s | sub: sub}, others, Map.new(members, fn {{_, _, id}, ref} -> {id, ref} end)}

      {:error, _} ->
        load(s)
    end
  end

  defp body(s, id, ref), do: s.module.body(id, DB.Ref.to_map(ref))

  defp publish(%{view: view} = s, areas, change) do
    generation = get(view, :generation, 0)
    :ets.insert(view.table, [{:generation, generation + 1}, {:revision, generation + 1}])
    :ets.delete_all_objects(view.memo)

    with {module, scope} <- s.observers do
      open = CellView.open(module, scope)
      # A new frame moves every cell, even one that contained nothing.
      cells = if change.frame, do: open, else: Spatial.touching(view.cells, areas, open)
      CellView.refresh(module, scope, cells)
    end

    if s.notify?, do: s.module.handle_change(s.arg, change)
    s
  end
end
