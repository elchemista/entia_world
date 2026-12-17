defmodule Examples do
  @moduledoc false

  def tmp_dir! do
    name = Base.url_encode64(:crypto.strong_rand_bytes(12))
    dir = Path.join(System.tmp_dir!(), "entia-world-#{name}")
    File.mkdir!(dir)
    dir
  end
end
