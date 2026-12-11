defmodule AshBatchSpike.MixProject do
  use Mix.Project

  def project do
    [
      app: :ash_batch_spike,
      version: "0.1.0-dev",
      elixir: "~> 1.18",
      deps: deps(),
      elixirc_paths: elixirc_paths(Mix.env())
    ]
  end

  def application,
    do: [mod: {AshBatchSpike.Application, []}, extra_applications: [:logger, :crypto]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:ash, "~> 3.40"},
      {:ash_postgres, "~> 2.0"},
      {:ash_typescript, "~> 0.19.3"},
      {:spark, "~> 2.7"},
      {:plug, "~> 1.18"},
      {:bandit, "~> 1.10", only: :test},
      {:oban, "~> 2.24"},
      {:ecto_sql, "~> 3.13"},
      {:postgrex, "~> 0.23.0"},
      {:jason, "~> 1.4"},
      {:picosat_elixir, "~> 0.2", only: :test}
    ]
  end
end
