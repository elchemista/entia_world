for name <- ~w(position asteroid expedition fleet capacity universe) do
  Code.require_file("#{name}.ex", __DIR__)
end
