defmodule EntiaWorld.MixProject do
  use Mix.Project

  def project do
    [
      app: :entia_world,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      aliases: [
        precommit: [
          "format --check-formatted",
          "compile --warnings-as-errors",
          "test",
          "credo --strict",
          "dialyzer"
        ]
      ],
      deps: deps()
    ]
  end

  def cli, do: [preferred_envs: [precommit: :test]]

  def application do
    [extra_applications: [:logger, :crypto], mod: {EntiaWorld.Application, []}]
  end

  defp elixirc_paths(:dev), do: ["lib", "examples", "bench"]
  defp elixirc_paths(:test), do: ["test/support" | elixirc_paths(:dev)]
  defp elixirc_paths(_), do: ["lib"]

  defp entia_db do
    path = Path.expand(System.get_env("ENTIA_DB_PATH", "../../personal/entia_db"), __DIR__)

    if File.regular?(Path.join(path, "lib/entia_db/transaction.ex")),
      do: {:entia_db, path: path, override: true},
      else: {:entia_db, github: "elchemista/entia_db", branch: "master"}
  end

  defp deps do
    [
      entia_db(),
      # Only for actors bound to existing records (EntiaWorld.Record).
      {:ecto, "~> 3.12", optional: true},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end
end
