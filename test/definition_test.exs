defmodule EntiaWorld.DefinitionTest do
  use ExUnit.Case, async: true

  for {name, body, problem} <- [
        {:again, "extension Realm.Trade", ~r/duplicate extension/},
        {:collision, "actor Realm.Market", ~r/duplicate actor/},
        {:unknown, "ruleset :trial, allow: [:missing]", ~r/invalid actor list/},
        {:missing, "ruleset :trial, laws: [Realm.GoldLimit]", ~r/missing required field gold/},
        {:duplicate_item, "item Woodland.Tonic\nitem Woodland.Tonic", ~r/duplicate item/},
        {:duplicate_recipe, ~S(catalog :recipe
          entry :recipe, "tea", Woodland.Recipe
          entry :recipe, "tea", Woodland.Recipe), ~r/duplicate entry/},
        {:unknown_catalog, ~S(entry :spell, "ice", Woodland.Recipe), ~r/undeclared catalog/},
        {:sensor, "sensor Woodland.Grove", ~r/missing .*radius/},
        {:placement, "placement Woodland.Grove", ~r/missing .*place/},
        {:bad_extension, "extension Examples.Position", ~r/missing .*__extension__/}
      ] do
    test "rejects #{name} in the world catalog at compile time" do
      assert_raise ArgumentError, unquote(Macro.escape(problem)), fn ->
        Code.compile_string("""
        defmodule InvalidWorld#{unquote(name)} do
          use EntiaWorld.World
          extension Realm.Trade
          #{unquote(body)}
        end
        """)
      end
    end
  end

  for {name, body, problem} <- [
        {:duplicate, "field :value, :integer\nfield :value, :integer", ~r/duplicate field/},
        {:handler, "command :walk", ~r/missing .*handle_command/},
        {:required, "ability Playground.Addition", ~r/missing required field/},
        {:command,
         "field :value, :integer\nability Playground.Addition\ncommand :add\ndef handle_command(_,_,ctx), do: ctx",
         ~r/duplicate command/},
        {:missing_law_field, "law Realm.GoldLimit", ~r/missing required field gold/},
        {:missing_callbacks, "law Examples.Position", ~r/invalid law/},
        {:reaction, "reacts_to :radiation, with: :absorb", ~r/missing .*absorb/},
        {:unbounded, "field :reach, :number\nemits :signal, radius: :reach", ~r/dynamic fields/},
        {:asset_uri, ~S|sprite "javascript:alert(1)"|, ~r/local asset or HTTPS/},
        {:asset_path, ~S|sprite "img/%2e%2e/picture.png"|, ~r/local asset or HTTPS/},
        {:asset_duplicate, "sprite \"one.webp\"\nsprite \"two.webp\"", ~r/duplicate asset/},
        {:variants, "field :value, :integer\nvariant :bad do\n defaults value: 1.5\nend",
         ~r/invalid defaults/},
        {:variant_key, "field :variant, :atom\nvariant :bad do\n sprite \"bad.png\"\nend",
         ~r/duplicate field/},
        {:invalid_range, "command :look, range: -2\ndef handle_command(_,_,ctx), do: ctx",
         ~r/invalid interaction range/},
        {:trait, "trait :ew_internal", ~r/reserved name/},
        {:invalid, "field :value, :integer, default: -1, min: 0", ~r/invalid default/}
      ] do
    test "rejects #{name} when the actor module compiles" do
      assert_raise ArgumentError, unquote(Macro.escape(problem)), fn ->
        Code.compile_string("""
        defmodule Invalid#{unquote(name)} do
          use EntiaWorld.Actor, type: :sample
          #{unquote(body)}
        end
        """)
      end
    end
  end
end
