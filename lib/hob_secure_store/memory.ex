defmodule HobSecureStore.Memory do
  @moduledoc """
  A store for an app's tests, gone when it stops:

      # config/test.exs
      config :hob_secure_store, backend: HobSecureStore.Memory

      # in a test
      start_supervised!(HobSecureStore.Memory)

  There is one for the whole VM, so the tests that use it can't be `async`. While it isn't
  started, every call is `{:error, :secure_store_unavailable}`, as on a machine without a store.
  """

  @behaviour HobSecureStore

  use Agent

  @doc "Starts an empty store."
  @spec start_link(term()) :: Agent.on_start()
  def start_link(_options) do
    # The process only owns the table: a process's state is shown when it crashes.
    Agent.start_link(fn -> :ets.new(__MODULE__, [:named_table, :public]) end)
  end

  @impl true
  def get(key) do
    if started?() do
      case :ets.lookup(__MODULE__, id(key)) do
        [{_id, value}] -> {:ok, value}
        [] -> :error
      end
    else
      {:error, :secure_store_unavailable}
    end
  end

  @impl true
  def put(key, value), do: change(&:ets.insert(&1, {id(key), value}))

  @impl true
  def delete(key), do: change(&:ets.delete(&1, id(key)))

  defp change(function) do
    if started?() do
      function.(__MODULE__)
      :ok
    else
      {:error, :secure_store_unavailable}
    end
  end

  defp started?, do: :ets.whereis(__MODULE__) != :undefined

  defp id(key), do: HobSecureStore.entry_id(HobSecureStore.settings!().service, key)
end
