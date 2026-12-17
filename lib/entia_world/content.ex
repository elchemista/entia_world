defprotocol EntiaWorld.Content do
  @moduledoc "Compile-time marker for modules that opt into a named content pack."
  def declaration(marker)
end
