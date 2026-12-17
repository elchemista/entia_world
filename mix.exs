defmodule EntiaWorld.MixProject do
  use Mix.Project

  def project do
    [
      app: :entia_world,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      aliases: [precommit: ["format --check-formatted", "compile --warnings-as-errors", "test"]],
      deps: deps()
    ]
  end

  def cli, do: [preferred_envs: [precommit: :test]]

  def application do
    [extra_applications: [:logger, :crypto], mod: {EntiaWorld.Application, []}]
  end

  defp deps do
    [{:entia_db, github: "elchemista/entia_db", branch: "master"}]
  end
end
