defmodule HobSecureStore do
  @moduledoc """
  Passwords and tokens in the system's own store: the Secret Service on Linux (GNOME Keyring,
  KWallet, KeePassXC), the Keychain on macOS, Credential Manager on Windows.

      config :hob_secure_store, service: "com.example.my_app"

      :ok = HobSecureStore.put("api_token", token)
      {:ok, ^token} = HobSecureStore.get("api_token")
      :ok = HobSecureStore.delete("api_token")
      :error = HobSecureStore.get("api_token")

  The functions and results are those of `MobSecureStore`, so code shared with a phone app can
  use either.

    * **Nothing is ever written anywhere else.** Without a store, or with a locked one, every call
      is `{:error, reason}`. `:error` alone means that nothing is stored at that key.
    * **`service` has no default.** All of a person's apps share one store, and a default would
      make two hob apps overwrite each other's `"api_token"`. Use the app's identifier, and never
      change it: values stored under the old one aren't found under the new one.
    * **Windows takes 2,560 bytes at most.** A longer value is `{:error, {:value_too_large, 2560}}`
      there and is stored everywhere else. Some sign-in tokens are longer; `status/0` has the
      limit.
    * **A call can take a while**, because the store is another program and can ask the person
      first. Don't call it where a window would have to wait. In a task, use a function:
      `Task.async(fn -> HobSecureStore.put(key, value) end)`. With `Task.async(HobSecureStore,
      :put, [key, value])` the value is in the log if the task crashes.

  Values and the messages of errors in the store are kept out of what this module raises. What
  you do with a value after that is up to you: don't assign it to a window or put it in a
  process's state, which crash reports and hob's inspector show.
  """

  alias HobSecureStore.Native

  @typedoc """
  Why the store didn't do what it was asked.

  `:secure_store_unavailable` is no store at all, or the native library didn't load. `:locked`
  means that the person has to unlock it first, or on macOS approve the app, and can't be asked
  from here. The tuples have the system's own error: the name of a D-Bus error, an `OSStatus` or a
  Windows error code.
  """
  @type reason ::
          :secure_store_unavailable
          | :locked
          | :permission_denied
          | :timeout
          | {:value_too_large, limit :: pos_integer()}
          | {:dbus, String.t()}
          | {:sec, integer()}
          | {:win32, non_neg_integer()}
          | term()

  @typedoc "The store as tools and agents see it. Has no keys and no values."
  @type status :: %{
          backend: module(),
          platform: :linux | :macos | :windows,
          service: String.t() | nil,
          available?: boolean(),
          problem: String.t() | nil,
          max_value_size: pos_integer() | nil
        }

  @doc "The value at `key`, or `:error` when there is none."
  @callback get(key :: String.t()) :: {:ok, binary()} | :error | {:error, reason()}

  @doc "Stores `value` at `key`, replacing what was there."
  @callback put(key :: String.t(), value :: binary()) :: :ok | {:error, reason()}

  @doc "Removes `key`. Removing one that isn't there is `:ok`."
  @callback delete(key :: String.t()) :: :ok | {:error, reason()}

  @doc """
  The value stored at `key`; `:error` when there is none.

  Raises `ArgumentError` if `key` isn't a non-empty UTF-8 string or `service` isn't configured.
  """
  @spec get(String.t()) :: {:ok, binary()} | :error | {:error, reason()}
  def get(key), do: call(:get, key, [])

  @doc "Stores `value`, any binary, at `key`. `:ok` means that the store has it."
  @spec put(String.t(), binary()) :: :ok | {:error, reason()}
  def put(key, value) do
    # Doesn't show what it got: it may be the secret in another shape.
    if not is_binary(value), do: raise(ArgumentError, "a value must be a binary")
    call(:put, key, [value])
  end

  @doc "Removes `key`. Removing one that isn't there is `:ok`."
  @spec delete(String.t()) :: :ok | {:error, reason()}
  def delete(key), do: call(:delete, key, [])

  @doc """
  Where values go: `HobSecureStore.Native`, or the module in `config :hob_secure_store, :backend`,
  such as `HobSecureStore.Memory` in tests.
  """
  @spec backend() :: module()
  def backend, do: Application.get_env(:hob_secure_store, :backend, Native)

  @doc """
  Whether the store can be used now, and if not, why. Asks the store, so it can take as long as
  `get/1`.
  """
  @spec status() :: status()
  def status do
    problem = problem()

    %{
      backend: backend(),
      platform: Native.platform(),
      service: Application.get_env(:hob_secure_store, :service),
      available?: problem == nil,
      problem: problem,
      max_value_size: Native.max_value_size(Native.platform())
    }
  end

  @doc false
  # What a backend stores `key` under. The length in front keeps "ab" + "c" apart from "a" + "bc".
  # A hash because a D-Bus string has no NUL, and names in Credential Manager ignore case.
  @spec entry_id(String.t(), String.t()) :: String.t()
  def entry_id(service, key) do
    :sha256
    |> :crypto.hash([<<byte_size(service)::64>>, service, key])
    |> Base.encode16(case: :lower)
  end

  @doc false
  @spec service!() :: String.t()
  def service! do
    service = Application.get_env(:hob_secure_store, :service)

    if valid_service?(service) do
      service
    else
      raise ArgumentError,
            "config :hob_secure_store, :service must be the app's identifier, such as " <>
              "\"com.example.my_app\" (letters, digits, dots, - and _), got: #{inspect(service)}"
    end
  end

  defp valid_service?(service) do
    is_binary(service) and byte_size(service) <= 255 and service =~ ~r/\A[A-Za-z0-9._-]+\z/
  end

  defp problem do
    cond do
      not valid_service?(Application.get_env(:hob_secure_store, :service)) ->
        "config :hob_secure_store, :service isn't set to an identifier"

      match?({:error, _reason}, result = get("hob_secure_store.status")) ->
        inspect(elem(result, 1))

      true ->
        nil
    end
  end

  defp call(function, key, rest) do
    if not (is_binary(key) and key != "" and String.valid?(key)) do
      raise ArgumentError, "a key must be a non-empty UTF-8 string"
    end

    _configured = service!()
    module = backend()

    # What a backend raises can hold the value: in its message, or in the arguments that a stack
    # trace keeps. So only the name of the error goes further.
    case attempt(module, function, [key | rest]) do
      {:returned, result} -> result
      {:failed, name} -> raise "#{inspect(module)}.#{function} failed with #{name}"
    end
  end

  defp attempt(module, function, arguments) do
    {:returned, apply(module, function, arguments)}
  catch
    :error, %name{} -> {:failed, inspect(name)}
    :error, name when is_atom(name) -> {:failed, inspect(name)}
    kind, _reason -> {:failed, "an #{kind}"}
  end
end
