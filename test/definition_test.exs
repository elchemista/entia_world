defmodule EntiaWorld.DefinitionTest do
  use ExUnit.Case, async: true

  for {name, body, problem} <- [
        {:again, "extension Realm.Trade", ~r/duplicate extension/},
        {:collision, "actor Realm.Market", ~r/duplicate actor/},
        {:unknown, "ruleset :trial, allow: [:missing]", ~r/invalid actor list/},
        {:missing, "ruleset :trial, laws: [Realm.GoldLimit]", ~r/missing required field gold/},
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
