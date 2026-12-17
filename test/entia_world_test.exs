defmodule EntiaWorldTest do
  use ExUnit.Case
  doctest EntiaWorld

  test "greets the world" do
    assert EntiaWorld.hello() == :world
  end
end
