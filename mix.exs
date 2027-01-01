defmodule Expipe.MixProject do
  use Mix.Project

  @version "0.1.0-rc.2.dev"

  # Mix is used only to compile and test. The `bin/expipe` launcher runs the
  # compiled modules on a plain `elixir` VM and never starts Mix.
  def project do
    [
      app: :expipe,
      version: @version,
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: false,
      deps: []
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  def application do
    [extra_applications: []]
  end
end
