defmodule HobSecureStore do
  @moduledoc """
  Passwords and tokens in the system's own store: the Secret Service on Linux, the Keychain on
  macOS, Credential Manager on Windows. The README says which of them have been tried.

      config :hob_secure_store, service: "com.example.my_app"

      :ok = HobSecureStore.put("api_token", token)
      {:ok, ^token} = HobSecureStore.get("api_token")
      :ok = HobSecureStore.delete("api_token")
      :error = HobSecureStore.get("api_token")

  These functions and their results are those of `MobSecureStore`, so code shared with a phone app
  can use either.

    * **Nothing is ever written anywhere else.** Without a store, or with a locked one, every call
      is `{:error, reason}`. `:error` alone means that nothing is stored at that key.
    * **`service` has no default.** All of a person's apps share one store, and a default would
      make two hob apps overwrite each other's `"api_token"`. Use the app's identifier, and never
      change it: values stored under the old one aren't found under the new one. Two copies of an
      app with the same `service` share their values, so give a development build its own.
    * **Windows takes 2,560 bytes at most.** A longer value is `{:error, {:value_too_large, 2560}}`
      there and is stored everywhere else. Some sign-in tokens are longer; `status/0` has the
      limit.
    * **A call can take a while**, because the store is another program and can ask the person
      first. Don't call it where a window would have to wait.
    * **`{:error, :locked}` needs `unlock/0`**, from a button and not on its own: it asks the
      person for a password.

  This module keeps values out of the errors it raises. What you do with a value after that is up
  to you. Every process that holds it can show it, in its log when it crashes, in a crash dump and
  in hob's inspector. So use it where you read it and hand on only the outcome:

      Task.async(fn ->
        with {:ok, token} <- HobSecureStore.get("api_token"), do: MyApp.Api.sign_in(token)
      end)

  Returning the token from that task would put it in the window's mailbox, and in the log if the
  window crashes on it. `Task.async(HobSecureStore, :put, [key, value])` does the same, because a
  task that crashes logs its arguments.
  """

  alias HobSecureStore.Native

  @typedoc """
  Why the store didn't do what it was asked.

  `:secure_store_unavailable` is no store at all, or the native library didn't load or broke.
  `:locked` means that the person has to unlock the store or this app's entries in it: see
  `unlock/0`. On macOS it means that the system wanted to ask the person and couldn't, as over ssh. The tuples have the system's own error: the name of a D-Bus error, an `OSStatus` or a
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

  @doc "Asks the person to unlock the store. A backend without it has nothing to unlock."
  @callback unlock() :: :ok | {:error, reason()}

  @optional_callbacks unlock: 0

  @doc """
  The value stored at `key`; `:error` when there is none.

  Raises `ArgumentError` if `key` isn't a non-empty UTF-8 string or the configuration is wrong.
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
  Asks the person to unlock the store, and answers when they have, or after five minutes.

  For a call that said `{:error, :locked}`, and only when the person has just done something that
  explains the question, such as clicking "Sign in". It's `:ok` at once when nothing is locked,
  and always on macOS, which asks by itself, and on Windows, which has nothing to unlock.

  `{:error, :permission_denied}` is a person who said no, or a system that couldn't show the
  question. A store may remember a no until the app is restarted, and then doesn't ask again.

  Some stores also lock each entry and ask which app may read it. The permission is at most for
  this run of the app, so `get/1` can say `:locked` again, after a restart or sooner. Offer signing
  in again as well: `put/2` can work where unlocking doesn't.
  """
  @spec unlock() :: :ok | {:error, reason()}
  def unlock do
    module = backend()
    Code.ensure_loaded(module)
    if function_exported?(module, :unlock, 0), do: run(module, :unlock, []), else: :ok
  end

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
    problem = settings_problem() || store_problem()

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
  @spec settings!() :: %{service: String.t(), timeout: pos_integer()}
  def settings! do
    if problem = settings_problem(), do: raise(ArgumentError, problem)
    %{service: Application.fetch_env!(:hob_secure_store, :service), timeout: timeout()}
  end

  defp settings_problem do
    service = Application.get_env(:hob_secure_store, :service)

    cond do
      not (is_binary(service) and byte_size(service) <= 255 and
               service =~ ~r/\A[A-Za-z0-9._-]+\z/) ->
        "config :hob_secure_store, :service must be the app's identifier, such as " <>
          "\"com.example.my_app\" (letters, digits, dots, - and _), got: #{inspect(service)}"

      # A day is far more than any call takes, and far less than the VM's longest wait.
      not (is_integer(timeout()) and timeout() in 1..86_400_000) ->
        "config :hob_secure_store, :timeout must be a number of milliseconds, " <>
          "got: #{inspect(timeout())}"

      true ->
        nil
    end
  end

  defp timeout, do: Application.get_env(:hob_secure_store, :timeout, 60_000)

  defp store_problem do
    case get("hob_secure_store.status") do
      {:error, reason} -> inspect(reason)
      _found_or_not -> nil
    end
  end

  defp call(function, key, rest) do
    if not (is_binary(key) and key != "" and String.valid?(key)) do
      raise ArgumentError, "a key must be a non-empty UTF-8 string"
    end

    run(backend(), function, [key | rest])
  end

  defp run(module, function, arguments) do
    # Here, because its message would be cut down below.
    _checked = settings!()

    # What a backend raises can hold the value: in its message, or in the arguments that a stack
    # trace keeps. So only the name of the error goes further.
    case attempt(module, function, arguments) do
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
