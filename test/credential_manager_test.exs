defmodule HobSecureStore.CredentialManagerTest do
  # Not async: one real Credential Manager. Only for a machine that is nobody's, as in CI:
  # HOB_CREDENTIAL_MANAGER=1 mix test --only credential_manager
  use ExUnit.Case, async: false
  use ExUnitProperties

  import HobSecureStore.TestSupport.Generators

  alias HobSecureStore.Native

  @moduletag :credential_manager

  setup_all do
    "1" = System.fetch_env!("HOB_CREDENTIAL_MANAGER")
    backend = Application.fetch_env!(:hob_secure_store, :backend)
    Application.put_env(:hob_secure_store, :backend, Native)
    on_exit(fn -> Application.put_env(:hob_secure_store, :backend, backend) end)
  end

  property "any key and value round-trip" do
    check all(key <- key(), value <- value(), byte_size(value) <= 2560) do
      assert HobSecureStore.put(key, value) == :ok
      assert HobSecureStore.get(key) == {:ok, value}
      assert HobSecureStore.delete(key) == :ok
      assert HobSecureStore.get(key) == :error
    end
  end

  test "a value that is too large is refused, and the one before stays" do
    largest = :crypto.strong_rand_bytes(2560)
    assert HobSecureStore.put("large", largest) == :ok
    assert HobSecureStore.put("large", largest <> "x") == {:error, {:value_too_large, 2560}}
    assert HobSecureStore.get("large") == {:ok, largest}
    assert HobSecureStore.delete("large") == :ok
  end

  # Windows loses one of two changes at the same moment, and says that both were made.
  test "no change is lost when many are made at once" do
    keys = for n <- 1..320, do: "at once #{n}"

    assert keys |> at_once(&HobSecureStore.put(&1, &1)) |> Enum.uniq() == [:ok]
    assert Enum.reject(keys, &(HobSecureStore.get(&1) == {:ok, &1})) == []

    assert keys |> at_once(&HobSecureStore.delete/1) |> Enum.uniq() == [:ok]
    assert Enum.reject(keys, &(HobSecureStore.get(&1) == :error)) == []
  end

  test "the self-test passes" do
    assert HobSecureStore.SelfTest.run(%{platform: :windows}) == :pass
  end

  defp at_once(keys, function) do
    keys
    |> Task.async_stream(function, max_concurrency: 16, timeout: 60_000)
    |> Enum.map(fn {:ok, result} -> result end)
  end
end
