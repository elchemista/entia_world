defmodule Playground.Sky do
  @moduledoc false
  # Moons follow planets, planets follow stars. The map object scales them all.
  @behaviour EntiaWorld.Families
  alias EntiaWorld.Families

  @impl true
  def frame(_, objects, roots, _) do
    scale = for {{:object, "chart", _}, row} <- objects, reduce: 1, do: (_ -> row["scale"])
    {%{scale: scale}, [{:scale, scale}, {:stars, Enum.count(roots, &(&1.kind == "star"))}]}
  end

  @impl true
  def body(_, %{"kind" => "gone"}), do: nil

  def body(id, row) do
    %{id: id, x: row["x"] || 0, y: row["y"] || 0, parent: row["parent"], kind: row["kind"]}
  end

  @impl true
  def parent(body), do: body.parent
  @impl true
  def tags(body), do: [body.kind]
  @impl true
  def frame?(before, after_, _), do: Enum.any?([before, after_], &(&1 && &1.kind == "star"))

  @impl true
  def family(root, members, frame) do
    send_count(root.id)

    %{
      at: {root.x * frame.scale, root.y * frame.scale},
      radius: length(members) - 1,
      rows: [{{:size, root.id}, length(members)}],
      awake: for(m <- members, do: {{:seen, m.id}, m.kind}),
      pinned: Enum.any?(members, &(&1.kind == "hole"))
    }
  end

  @impl true
  def handle_change({pid, _}, change), do: send(pid, {:sky, change})

  defp send_count(id), do: send(hd(Process.get(:"$ancestors")), {:computed, id})

  def name(pid), do: {:sky, pid}
  def lookup(pid), do: Families.lookup(name(pid))
end
