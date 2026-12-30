defmodule HobSecureStore.Native do
  @moduledoc """
  The system's own store, through `HobSecureStore.NIF`.

  In the store an entry carries the configured `service`, which a person can read in their
  password manager, and a hash of `service` and key, which they can't.

  A call gives up with `{:error, :timeout}` after a minute, or after
  `config :hob_secure_store, timeout: milliseconds`. A change that timed out may still be made, if
  the store was waiting for the person and they answer later.

  On Linux new values go to the default keyring, and values are found in any keyring.
  """

  @behaviour HobSecureStore

  alias HobSecureStore.NIF

  # CRED_MAX_CREDENTIAL_BLOB_SIZE in wincred.h.
  @windows_limit 2560

  # A person has to find and type a password.
  @unlock_timeout 300_000

  # The native side has the same timeout, where the system lets it, and a better answer.
  @grace 500

  @impl true
  def get(key), do: get(key, timeout())

  @doc false
  @spec get(String.t(), pos_integer()) ::
          {:ok, binary()} | :error | {:error, HobSecureStore.reason()}
  def get(key, timeout), do: ask(&NIF.store_get(&1, &2, id(&2, key), timeout), timeout)

  @impl true
  def put(key, value), do: put(key, value, timeout(), platform())

  @doc false
  # Takes the platform so that a test on another one can see that the size is checked.
  @spec put(String.t(), binary(), pos_integer(), :linux | :macos | :windows) ::
          :ok | {:error, HobSecureStore.reason()}
  def put(key, value, timeout, platform) do
    limit = max_value_size(platform)

    if limit && byte_size(value) > limit do
      {:error, {:value_too_large, limit}}
    else
      ask(&NIF.store_put(&1, &2, id(&2, key), timeout, value), timeout)
    end
  end

  @impl true
  def delete(key), do: delete(key, timeout())

  @doc false
  @spec delete(String.t(), pos_integer()) :: :ok | {:error, HobSecureStore.reason()}
  def delete(key, timeout), do: ask(&NIF.store_delete(&1, &2, id(&2, key), timeout), timeout)

  @impl true
  def unlock, do: ask(&NIF.store_unlock(&1, &2, @unlock_timeout), @unlock_timeout)

  @doc "Whether the native library is there. If not, every call is `:secure_store_unavailable`."
  @spec loaded?() :: boolean()
  def loaded?, do: Code.ensure_loaded?(NIF)

  @doc "The most bytes a value can have on `platform`, or `nil` for no limit of its own."
  @spec max_value_size(:linux | :macos | :windows) :: pos_integer() | nil
  def max_value_size(:windows), do: @windows_limit
  def max_value_size(_platform), do: nil

  @doc false
  @spec platform() :: :linux | :macos | :windows
  def platform do
    case :os.type() do
      {:win32, _name} -> :windows
      {:unix, :darwin} -> :macos
      {:unix, _name} -> :linux
    end
  end

  defp timeout, do: HobSecureStore.settings!().timeout

  defp id(service, key), do: HobSecureStore.entry_id(service, key)

  @doc false
  # Public so that a test can put a native side here that never answers, as macOS's may not.
  @spec ask((pid(), String.t() -> :ok), pos_integer()) :: term()
  def ask(function, timeout) do
    if loaded?() do
      service = HobSecureStore.settings!().service
      limit = timeout + @grace
      alias = :erlang.alias([:reply])
      relay = spawn(fn -> relay(alias, limit) end)
      :ok = function.(relay, service)
      await(alias, limit)
    else
      {:error, :secure_store_unavailable}
    end
  end

  # The native side can only send to a pid. An answer that comes after we gave up must not end up
  # in the caller's mailbox, which may be a window's; an alias that is no longer one swallows it.
  defp relay(alias, limit) do
    # Keeps the value out of a crash dump while it passes through.
    Process.flag(:sensitive, true)

    receive do
      answer -> send(alias, {alias, answer})
    after
      limit -> :gave_up
    end
  end

  defp await(alias, limit) do
    receive do
      {^alias, answer} -> answer
    after
      limit ->
        :erlang.unalias(alias)

        # It may have come just before.
        receive do
          {^alias, answer} -> answer
        after
          0 -> {:error, :timeout}
        end
    end
  end
end
