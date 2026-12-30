defmodule HobSecureStoreTest do
  # Not async: the backend, the service and the store in memory are the whole VM's.
  use ExUnit.Case, async: false
  use ExUnitProperties

  import ExUnit.CaptureLog
  import HobSecureStore.TestSupport.Generators

  alias HobSecureStore.{Memory, Native, NIF}

  @secret "sw0rdfish-that-must-not-show"

  # Every way a backend can go wrong with the value in its hands.
  defmodule Broken do
    @behaviour HobSecureStore

    @impl true
    def get(_key), do: {:error, {:dbus, "org.example.Error.Broken"}}

    @impl true
    def put("raises", value), do: raise("can't store #{value}")
    def put("throws", value), do: throw(value)
    def put("exits", value), do: exit({:cant_store, value})
    def put("matches", value), do: :ok = value
    def put("calls nothing", value), do: apply(NoSuchStore, :put, [value])

    @impl true
    def delete(_key), do: :ok
  end

  setup do
    before = Application.get_all_env(:hob_secure_store)
    on_exit(fn -> Application.put_all_env(hob_secure_store: before) end)
    start_supervised!(Memory)
    :ok
  end

  defp use_backend(module), do: Application.put_env(:hob_secure_store, :backend, module)
  defp use_service(service), do: Application.put_env(:hob_secure_store, :service, service)

  describe "the store" do
    test "keeps, replaces and removes a value; a key without one is :error" do
      assert HobSecureStore.get("token") == :error
      assert HobSecureStore.put("token", "one") == :ok
      assert HobSecureStore.put("token", <<0, 255>>) == :ok
      assert HobSecureStore.get("token") == {:ok, <<0, 255>>}
      assert HobSecureStore.delete("token") == :ok
      assert HobSecureStore.get("token") == :error
      assert HobSecureStore.delete("token") == :ok
    end

    property "any key gives back the last value it was given" do
      check all(key <- key(), first <- value(), last <- value()) do
        assert HobSecureStore.put(key, first) == :ok
        assert HobSecureStore.put(key, last) == :ok
        assert HobSecureStore.get(key) == {:ok, last}
        assert HobSecureStore.delete(key) == :ok
        assert HobSecureStore.get(key) == :error
      end
    end

    property "two apps never see each other's values, nor do two keys of one app" do
      check all({{service, key}, {other_service, other_key}} <- two_entries()) do
        use_service(service)
        :ok = HobSecureStore.put(key, "one")
        use_service(other_service)
        assert HobSecureStore.get(other_key) == :error
        :ok = HobSecureStore.put(other_key, "other")
        :ok = HobSecureStore.delete(other_key)

        use_service(service)
        assert HobSecureStore.get(key) == {:ok, "one"}
        :ok = HobSecureStore.delete(key)
      end
    end

    test "names that differ only in case stay apart where a store ignores case" do
      ids =
        for service <- ["app", "App"],
            key <- ["k", "K"],
            do: HobSecureStore.entry_id(service, key)

      assert ids |> Enum.uniq_by(&String.downcase/1) |> length() == 4
      assert Enum.all?(ids, &(&1 =~ ~r/\A[0-9a-f]{64}\z/))
    end
  end

  describe "arguments" do
    test "a key is a non-empty UTF-8 string" do
      for key <- ["", <<255>>, :token, nil, ~c"token"] do
        assert_raise ArgumentError, ~r/a key must be/, fn -> HobSecureStore.get(key) end
        assert_raise ArgumentError, ~r/a key must be/, fn -> HobSecureStore.put(key, "") end
        assert_raise ArgumentError, ~r/a key must be/, fn -> HobSecureStore.delete(key) end
      end
    end

    test "there is no default service, because two apps would share it" do
      for service <- [nil, "", "with space", "a\0b", String.duplicate("a", 256), :app] do
        use_service(service)
        assert_raise ArgumentError, ~r/:service must be/, fn -> HobSecureStore.get("token") end
        assert %{available?: false, problem: problem} = HobSecureStore.status()
        assert problem =~ ":service isn't set"
      end
    end
  end

  describe "a secret never shows" do
    test "in the error of a backend that fails with it, or in the log" do
      use_backend(Broken)

      for {key, name} <- [
            {"raises", "RuntimeError"},
            {"throws", "a throw"},
            {"exits", "an exit"},
            {"matches", "an error"},
            {"calls nothing", ":undef"},
            {"has no clause", ":function_clause"}
          ] do
        {error, stacktrace} = failure(fn -> HobSecureStore.put(key, @secret) end)
        assert Exception.message(error) =~ "HobSecureStoreTest.Broken.put failed with"
        assert Exception.message(error) =~ name |> String.split() |> List.last()

        refute inspect({error, stacktrace}, limit: :infinity, printable_limit: :infinity) =~
                 @secret

        log = capture_log(fn -> crash(fn -> HobSecureStore.put(key, @secret) end) end)
        assert log =~ "failed with"
        refute log =~ @secret
      end
    end

    test "in the error for a value or a key of the wrong type" do
      for {key, value} <- [
            {"token", {:secret, @secret}},
            {"token", String.to_charlist(@secret)},
            {<<@secret, 255>>, "x"}
          ] do
        {error, stacktrace} = failure(fn -> HobSecureStore.put(key, value) end)
        shown = inspect({error, stacktrace}, limit: :infinity, printable_limit: :infinity)
        refute shown =~ @secret
        refute shown =~ inspect(String.to_charlist(@secret), charlists: :as_lists)
      end
    end

    test "in the status, or in the state of the store in memory" do
      :ok = HobSecureStore.put("token", @secret)
      memory = :ets.info(Memory, :owner)

      refute inspect(HobSecureStore.status()) =~ @secret
      refute inspect(:sys.get_status(memory), limit: :infinity) =~ @secret
    end
  end

  describe "status/0" do
    test "says what is used and that it works, as plain data" do
      assert HobSecureStore.status() == %{
               backend: Memory,
               platform: Native.platform(),
               service: "com.example.hob-secure-store-test",
               available?: true,
               problem: nil,
               max_value_size: Native.max_value_size(Native.platform())
             }

      assert JSON.encode!(HobSecureStore.status()) =~ "com.example.hob-secure-store-test"
    end

    test "says why a store can't be used" do
      stop_supervised!(Memory)
      assert %{available?: false, problem: ":secure_store_unavailable"} = HobSecureStore.status()
      assert HobSecureStore.put("token", @secret) == {:error, :secure_store_unavailable}

      use_backend(Broken)
      assert %{available?: false, problem: problem} = HobSecureStore.status()
      assert problem =~ "org.example.Error.Broken"
    end
  end

  describe "the system's store" do
    test "is the default" do
      Application.delete_env(:hob_secure_store, :backend)
      assert HobSecureStore.backend() == Native
    end

    test "a value too large for Windows is refused there, with the limit" do
      largest = String.duplicate("x", 2560)
      too_large = largest <> "x"

      assert Native.check_size(largest, :windows) == :ok
      assert Native.check_size(too_large, :windows) == {:error, {:value_too_large, 2560}}
      assert Native.check_size(too_large, :linux) == :ok
      assert Native.check_size(too_large, :macos) == :ok
    end

    # Loads the library, but asks it nothing.
    test "has its native library" do
      assert Native.loaded?()
      assert function_exported?(NIF, :store_get, 2)
    end
  end

  test "hob accepts the manifest" do
    assert {:ok, [plugin]} = Hob.Plugin.load([:hob_secure_store])
    assert %{kind: :service, nifs: [NIF], selftest: HobSecureStore.SelfTest} = plugin
    assert {:ok, _facts} = Hob.Plugin.Packaging.merge([plugin])
  end

  defp failure(function) do
    function.()
    flunk("nothing was raised")
  rescue
    error in [ArgumentError, RuntimeError] -> {error, __STACKTRACE__}
  end

  # As in a process of an app, with nothing to catch it. A task logs its crash before it ends.
  defp crash(function) do
    {:ok, pid} =
      Task.start(fn ->
        receive do: (:go -> function.())
      end)

    ref = Process.monitor(pid)
    send(pid, :go)
    assert_receive {:DOWN, ^ref, :process, ^pid, reason}
    refute inspect(reason, limit: :infinity, printable_limit: :infinity) =~ @secret
  end
end
