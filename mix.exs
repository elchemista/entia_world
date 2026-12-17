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

  defp deps do
    [
      {:entia_db, github: "elchemista/entia_db", branch: "master"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false}
    ]
  end
end
