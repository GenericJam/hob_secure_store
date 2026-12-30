defmodule HobSecureStore.MixProject do
  use Mix.Project

  @version "0.1.0-dev"
  @source_url "https://github.com/GenericJam/hob_secure_store"

  def project do
    [
      app: :hob_secure_store,
      version: @version,
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases(),
      description:
        "Passwords and tokens in the system's own store: the Secret Service on Linux, " <>
          "the Keychain on macOS, Credential Manager on Windows.",
      package: package(),
      docs: [
        main: "readme",
        extras: ["README.md"]
      ],
      source_url: @source_url
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto]]

  # `mix ci` ends in `mix test`, which refuses to run in :dev from an alias.
  def cli, do: [preferred_envs: [ci: :test]]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp aliases do
    [
      setup: ["deps.get", "cmd git config core.hooksPath .githooks"],
      ci: [
        "compile --warnings-as-errors",
        "format --check-formatted",
        "credo --strict",
        "ex_dna --max-clones 0",
        "cmd --cd native/hob_secure_store_nif cargo fmt --check",
        "cmd --cd native/hob_secure_store_nif cargo clippy --locked -- -D warnings",
        "test",
        "test.keyring"
      ],
      "test.keyring": "cmd test/keyring/run.sh"
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => @source_url},
      files: ~w(lib priv/hob_plugin.exs native/hob_secure_store_nif/src
                native/hob_secure_store_nif/Cargo.toml native/hob_secure_store_nif/Cargo.lock
                mix.exs README.md CHANGELOG.md LICENSE)
    ]
  end

  # mix_unused is left out on purpose: 0.4.1 crashes on OTP 28 and later.
  defp deps do
    [
      {:rustler, "~> 0.38", runtime: false},
      # For the test that hob accepts priv/hob_plugin.exs and can run the self-test. The code
      # itself doesn't use hob. To be the package from Hex once there is one.
      {:hob_core, path: "../core-plugins", only: :test},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_slop, "~> 0.4", only: [:dev, :test], runtime: false},
      {:jump_credo_checks, "~> 0.1.0", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.5", only: [:dev, :test], runtime: false},
      {:reach, "~> 2.7", only: [:dev, :test], runtime: false},
      # Run as `mix do app.start + deps.audit`: alone it can fail because
      # yaml_elixir isn't started.
      {:mix_audit, "~> 2.1", only: [:dev, :test], runtime: false},
      {:stream_data, "~> 1.4", only: [:dev, :test]},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false}
    ]
  end
end
