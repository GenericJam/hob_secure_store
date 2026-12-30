defmodule HobSecureStore.MixProject do
  use Mix.Project

  @version "0.1.0-dev"
  @source_url "https://github.com/GenericJam/hob_secure_store"

  # hob isn't on Hex yet. To move to a newer one: change the commit, `mix deps.update hob`.
  @hob_ref "d30a974a8c732419dd4dbc1f819f194057fde344"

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
        source_url_pattern: @source_url <> "/blob/main/%{path}#L%{line}",
        extras: [
          "README.md": [title: "hob_secure_store"],
          "CHANGELOG.md": [title: "Changelog"]
        ]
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

  # Only for the tests that hob accepts priv/hob_plugin.exs and can run the self-test: the code
  # itself doesn't use hob. HOB_CHECKOUT names a checkout of the hob repository, for work on both
  # at once.
  defp hob do
    case System.get_env("HOB_CHECKOUT") do
      unset when unset in [nil, ""] ->
        {:hob,
         git: "https://github.com/GenericJam/hob.git",
         ref: @hob_ref,
         sparse: "apps/hob",
         only: :test}

      checkout ->
        {:hob, path: Path.join(Path.expand(checkout), "apps/hob"), only: :test}
    end
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{
        "GitHub" => @source_url,
        "Changelog" => @source_url <> "/blob/main/CHANGELOG.md"
      },
      files: ~w(lib priv/hob_plugin.exs native/hob_secure_store_nif/src
                native/hob_secure_store_nif/Cargo.toml native/hob_secure_store_nif/Cargo.lock
                mix.exs README.md CHANGELOG.md LICENSE)
    ]
  end

  # mix_unused is left out on purpose: 0.4.1 crashes on OTP 28 and later.
  defp deps do
    [
      {:rustler, "~> 0.38", runtime: false},
      hob(),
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
