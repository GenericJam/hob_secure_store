defmodule HobSecureStore.Native do
  @moduledoc """
  The system's own store, through `HobSecureStore.NIF`.

  In the store an entry carries the configured `service`, which a person can read in their
  password manager, and a hash of `service` and key, which they can't.

  On Linux only the default keyring is used. A locked one is `{:error, :locked}`: hob doesn't ask
  the person to unlock it. Some stores ask them about each change, so a call there gives up with
  `{:error, :timeout}` after a minute, or after `config :hob_secure_store, timeout: milliseconds`.
  A change that timed out may still be made, if the person answers later.
  """

  @behaviour HobSecureStore

  alias HobSecureStore.NIF

  # CRED_MAX_CREDENTIAL_BLOB_SIZE in wincred.h.
  @windows_limit 2560

  @impl true
  def get(key), do: ask(&NIF.store_get(&1, &2, &3), key)

  @impl true
  def put(key, value), do: put(key, value, platform())

  @doc false
  # Takes the platform so that a test on another one can see that the size is checked.
  @spec put(String.t(), binary(), :linux | :macos | :windows) ::
          :ok | {:error, HobSecureStore.reason()}
  def put(key, value, platform) do
    limit = max_value_size(platform)

    if limit && byte_size(value) > limit do
      {:error, {:value_too_large, limit}}
    else
      ask(&NIF.store_put(&1, &2, &3, value), key)
    end
  end

  @impl true
  def delete(key), do: ask(&NIF.store_delete(&1, &2, &3), key)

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

  defp ask(function, key) do
    if loaded?() do
      service = HobSecureStore.service!()
      timeout = Application.get_env(:hob_secure_store, :timeout, 60_000)
      function.(service, HobSecureStore.entry_id(service, key), timeout)
    else
      {:error, :secure_store_unavailable}
    end
  end
end
