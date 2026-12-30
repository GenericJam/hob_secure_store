defmodule HobSecureStore.Native do
  @moduledoc """
  The system's own store, through `HobSecureStore.NIF`.

  In the store an entry carries the configured `service`, which a person can read in their
  password manager, and a hash of `service` and key, which they can't.

  On Linux only the default keyring is used. A locked one is `{:error, :locked}`: hob doesn't ask
  the person to unlock it.
  """

  @behaviour HobSecureStore

  alias HobSecureStore.NIF

  # CRED_MAX_CREDENTIAL_BLOB_SIZE in wincred.h.
  @windows_limit 2560

  @impl true
  def get(key), do: ask(&NIF.store_get(&1, &2), key)

  @impl true
  def put(key, value) do
    with :ok <- check_size(value, platform()) do
      ask(&NIF.store_put(&1, &2, value), key)
    end
  end

  @impl true
  def delete(key), do: ask(&NIF.store_delete(&1, &2), key)

  @doc "Whether the native library is there. If not, every call is `:secure_store_unavailable`."
  @spec loaded?() :: boolean()
  def loaded?, do: Code.ensure_loaded?(NIF)

  @doc "The most bytes a value can have on `platform`, or `nil` for no limit of its own."
  @spec max_value_size(:linux | :macos | :windows) :: pos_integer() | nil
  def max_value_size(:windows), do: @windows_limit
  def max_value_size(_platform), do: nil

  @doc false
  @spec check_size(binary(), :linux | :macos | :windows) ::
          :ok | {:error, HobSecureStore.reason()}
  def check_size(value, platform) do
    case max_value_size(platform) do
      limit when is_integer(limit) and byte_size(value) > limit ->
        {:error, {:value_too_large, limit}}

      _fits ->
        :ok
    end
  end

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
      function.(service, HobSecureStore.entry_id(service, key))
    else
      {:error, :secure_store_unavailable}
    end
  end
end
