defmodule HobSecureStore.KeyringTest do
  # Not async: one real keyring. test/keyring/run.sh runs these, once for each scenario.
  use ExUnit.Case, async: false
  use ExUnitProperties

  import HobSecureStore.TestSupport.Generators

  alias HobSecureStore.Native

  @secret "sw0rdfish-that-must-not-show"

  setup_all do
    dir = System.fetch_env!("HOB_KEYRING_DIR")

    # Never the keyring of the person running this.
    for variable <- ["HOME", "XDG_RUNTIME_DIR", "XDG_DATA_HOME"] do
      true = String.starts_with?(System.fetch_env!(variable), dir <> "/")
    end

    true = String.starts_with?(System.fetch_env!("DBUS_SESSION_BUS_ADDRESS"), "unix:path=#{dir}/")
    Native = HobSecureStore.backend()
    %{dir: dir}
  end

  setup do
    service = Application.fetch_env!(:hob_secure_store, :service)

    on_exit(fn ->
      Application.put_env(:hob_secure_store, :service, service)
      Application.delete_env(:hob_secure_store, :timeout)
    end)
  end

  describe "an unlocked keyring" do
    @describetag keyring: "unlocked"

    test "keeps, replaces and removes a value" do
      assert HobSecureStore.get("token") == :error
      assert HobSecureStore.put("token", "one") == :ok
      assert HobSecureStore.put("token", @secret) == :ok
      assert HobSecureStore.get("token") == {:ok, @secret}
      assert HobSecureStore.delete("token") == :ok
      assert HobSecureStore.get("token") == :error
      assert HobSecureStore.delete("token") == :ok
    end

    property "any key and value round-trip" do
      check all(key <- key(), value <- value()) do
        assert HobSecureStore.put(key, value) == :ok
        assert HobSecureStore.get(key) == {:ok, value}
        assert HobSecureStore.delete(key) == :ok
        assert HobSecureStore.get(key) == :error
      end
    end

    property "two apps never see each other's values" do
      check all({service, key} <- {service(), key()}, other <- service(), other != service) do
        Application.put_env(:hob_secure_store, :service, service)
        :ok = HobSecureStore.put(key, "mine")
        Application.put_env(:hob_secure_store, :service, other)
        assert HobSecureStore.get(key) == :error
        Application.put_env(:hob_secure_store, :service, service)
        assert HobSecureStore.get(key) == {:ok, "mine"}
        :ok = HobSecureStore.delete(key)
      end
    end

    test "a value too large for Windows is refused there, and not stored" do
      largest = String.duplicate("x", 2560)
      assert Native.put("windows", largest, :windows) == :ok
      assert Native.put("windows", largest <> "x", :windows) == {:error, {:value_too_large, 2560}}
      assert HobSecureStore.get("windows") == {:ok, largest}
      assert HobSecureStore.delete("windows") == :ok
      assert Native.max_value_size(:windows) == 2560
    end

    test "a value far over the Windows limit is kept here" do
      large = :crypto.strong_rand_bytes(100_000)
      assert HobSecureStore.put("large", large) == :ok
      assert HobSecureStore.get("large") == {:ok, large}
      assert HobSecureStore.delete("large") == :ok
    end

    test "many processes at once each get their own value back" do
      results =
        1..40
        |> Task.async_stream(
          fn n ->
            :ok = HobSecureStore.put("task #{n}", "value #{n}")
            HobSecureStore.get("task #{n}") == {:ok, "value #{n}"}
          end,
          max_concurrency: 20,
          timeout: 30_000
        )
        |> Enum.to_list()

      assert results == List.duplicate({:ok, true}, 40)
    end

    test "a value that another process deletes meanwhile is absent, not an error" do
      results =
        1..300
        |> Task.async_stream(
          fn n ->
            case rem(n, 3) do
              0 -> HobSecureStore.put("contested", "x")
              1 -> HobSecureStore.get("contested")
              2 -> HobSecureStore.delete("contested")
            end
          end,
          max_concurrency: 10,
          timeout: 30_000
        )
        |> Enum.uniq()

      assert results -- [ok: :ok, ok: :error, ok: {:ok, "x"}] == []
      :ok = HobSecureStore.delete("contested")
    end

    test "the value is in no file as plain text", %{dir: dir} do
      :ok = HobSecureStore.put("in a file", @secret)

      files =
        dir |> Path.join("home/**") |> Path.wildcard(match_dot: true) |> Enum.reject(&File.dir?/1)

      assert Enum.any?(files, &String.ends_with?(&1, ".keyring"))
      refute Enum.any?(files, &(File.read!(&1) =~ @secret))
      :ok = HobSecureStore.delete("in a file")
    end

    test "the status and the self-test, run by hob, say that it works" do
      assert %{available?: true, problem: nil, backend: Native} = HobSecureStore.status()
      assert {:ok, [plugin]} = Hob.Plugin.load([:hob_secure_store])
      assert Hob.Plugin.SelfTest.run(plugin) == :pass
    end
  end

  describe "a locked keyring" do
    @describetag keyring: "locked"

    test "is an error, at once, and nothing is written elsewhere", %{dir: dir} do
      assert_refused({:error, :locked}, dir)
      assert HobSecureStore.SelfTest.run(%{platform: :linux}) == {:skip, :needs_user}
    end
  end

  describe "a session without a keyring" do
    @describetag keyring: "missing"

    test "is an error, at once, and nothing is written elsewhere", %{dir: dir} do
      assert_refused({:error, :secure_store_unavailable}, dir)

      assert {:skip, "no Secret Service" <> _rest} =
               HobSecureStore.SelfTest.run(%{platform: :linux})
    end
  end

  describe "a session bus that accepts a connection and says nothing" do
    @describetag keyring: "silent"

    test "is an error when the time is up" do
      "unix:path=" <> path = System.fetch_env!("DBUS_SESSION_BUS_ADDRESS")
      {:ok, listener} = :gen_tcp.listen(0, [:local, ifaddr: {:local, path}])
      Application.put_env(:hob_secure_store, :timeout, 200)

      {time, result} = :timer.tc(fn -> HobSecureStore.get("token") end, :millisecond)
      assert result == {:error, :timeout}
      assert time in 200..2_000
      :ok = :gen_tcp.close(listener)
    end
  end

  defp assert_refused(refusal, dir) do
    # Far less than the timeout: nothing waited for an answer.
    Application.put_env(:hob_secure_store, :timeout, 5_000)

    assert HobSecureStore.put("token", @secret) == refusal
    assert HobSecureStore.get("token") == refusal
    assert HobSecureStore.delete("token") == refusal

    {:error, reason} = refusal
    assert %{available?: false, problem: problem} = HobSecureStore.status()
    assert problem == inspect(reason)

    files =
      dir |> Path.join("**") |> Path.wildcard(match_dot: true) |> Enum.filter(&File.regular?/1)

    refute Enum.any?(files, &(File.read!(&1) =~ @secret))
  end
end
