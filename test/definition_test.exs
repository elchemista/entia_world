defmodule EntiaWorld.DefinitionTest do
  use ExUnit.Case, async: true

  for {name, body, problem} <- [
        {:duplicate, "field :value, :integer\nfield :value, :integer", ~r/duplicate field/},
        {:handler, "command :walk", ~r/missing .*handle_command/},
        {:required, "ability Playground.Addition", ~r/missing required field/},
        {:command,
         "field :value, :integer\nability Playground.Addition\ncommand :add\ndef handle_command(_,_,ctx), do: ctx",
         ~r/duplicate command/},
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
