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
      assert Native.put("windows", largest, 5_000, :windows) == :ok

      assert Native.put("windows", largest <> "x", 5_000, :windows) ==
               {:error, {:value_too_large, 2560}}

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

    test "a value is found after the person makes another keyring the default" do
      :ok = HobSecureStore.put("moved", "old")
      {_, 0} = System.cmd("/usr/bin/python3", ["test/keyring/second_keyring.py"])

      assert HobSecureStore.get("moved") == {:ok, "old"}
      assert HobSecureStore.put("moved", "new") == :ok
      assert HobSecureStore.get("moved") == {:ok, "new"}
      assert HobSecureStore.delete("moved") == :ok
      assert HobSecureStore.get("moved") == :error

      # Also in the keyring that was the default.
      {_, 0} = service_call("SetAlias", ["default", "/org/freedesktop/secrets/collection/login"])
      assert HobSecureStore.get("moved") == :error
    end

    test "unlock/0 has nothing to do" do
      assert HobSecureStore.unlock() == :ok
    end

    test "the status and the self-test, run by hob, say that it works" do
      assert %{available?: true, problem: nil, backend: Native} = HobSecureStore.status()
      assert {:ok, [plugin]} = Hob.Plugin.load([:hob_secure_store])
      assert Hob.Plugin.SelfTest.run(plugin) == :pass
    end
  end

  describe "a store that was started again" do
    @describetag keyring: "restarted"

    test "is found again, with what was stored in it" do
      assert HobSecureStore.put("token", @secret) == :ok
      stop_store()
      assert HobSecureStore.get("token") == {:error, :secure_store_unavailable}

      daemon = "gnome-keyring-daemon --unlock --foreground --components=secrets"
      start_store("printf 'not a real password' | #{daemon}")

      assert HobSecureStore.get("token") == {:ok, @secret}
      assert HobSecureStore.put("token", "new") == :ok
      assert HobSecureStore.delete("token") == :ok
      assert HobSecureStore.get("token") == :error
    end
  end

  describe "a store that asks who may read each entry, as KeePassXC does" do
    @describetag keyring: "permissions"

    setup %{dir: dir} do
      # Each test has a service of its own, so that it finds none of the others' entries.
      service = "com.example.test-#{System.unique_integer([:positive])}"
      Application.put_env(:hob_secure_store, :service, service)

      on_exit(fn ->
        for file <- ~w(answer dialogs forget lock), do: File.rm(Path.join(dir, file))
      end)
    end

    test "keeps, gives back and removes what this run of the app stored, without a question",
         %{dir: dir} do
      assert HobSecureStore.get("token") == :error
      assert HobSecureStore.put("token", "one") == :ok
      assert HobSecureStore.get("token") == {:ok, "one"}
      assert HobSecureStore.put("token", @secret) == :ok
      assert HobSecureStore.get("token") == {:ok, @secret}
      assert dialogs(dir) == []

      assert HobSecureStore.delete("token") == :ok
      assert HobSecureStore.get("token") == :error
    end

    test "after a restart entries are locked until unlock/0 asks, once for all", %{dir: dir} do
      :ok = HobSecureStore.put("token", @secret)
      :ok = HobSecureStore.put("other", "x")
      File.touch!(Path.join(dir, "forget"))

      assert HobSecureStore.get("token") == {:error, :locked}
      assert HobSecureStore.delete("token") == {:error, :locked}
      assert HobSecureStore.get("not stored") == :error
      assert dialogs(dir) == []

      assert HobSecureStore.unlock() == :ok
      assert dialogs(dir) == ["access 2"]
      assert HobSecureStore.get("token") == {:ok, @secret}
      assert HobSecureStore.get("other") == {:ok, "x"}
      assert HobSecureStore.unlock() == :ok
      assert dialogs(dir) == ["access 2"]
      assert HobSecureStore.delete("token") == :ok
      assert HobSecureStore.get("token") == :error
    end

    test "a locked database is :locked without a question, until unlock/0 asks", %{dir: dir} do
      :ok = HobSecureStore.put("token", @secret)
      File.touch!(Path.join(dir, "lock"))

      assert HobSecureStore.get("token") == {:error, :locked}
      assert HobSecureStore.put("token", "x") == {:error, :locked}
      assert HobSecureStore.delete("token") == {:error, :locked}
      assert dialogs(dir) == []

      assert HobSecureStore.unlock() == :ok
      assert dialogs(dir) == ["password"]
      assert HobSecureStore.get("token") == {:ok, @secret}
    end

    test "a person who says no is :permission_denied, and isn't asked again", %{dir: dir} do
      :ok = HobSecureStore.put("token", @secret)
      File.write!(Path.join(dir, "answer"), "deny")
      File.touch!(Path.join(dir, "forget"))

      for _try <- 1..2 do
        assert HobSecureStore.unlock() == {:error, :permission_denied}
        assert HobSecureStore.get("token") == {:error, :locked}
        assert dialogs(dir) == ["access 1"]
      end

      assert HobSecureStore.put("other", "x") == :ok
    end

    test "a person who says no for good can't be stored for either", %{dir: dir} do
      :ok = HobSecureStore.put("token", @secret)
      File.write!(Path.join(dir, "answer"), "deny-all")
      File.touch!(Path.join(dir, "forget"))

      assert HobSecureStore.unlock() == {:error, :permission_denied}
      assert HobSecureStore.put("other", "x") == {:error, :permission_denied}
      assert HobSecureStore.unlock() == {:error, :permission_denied}
      assert dialogs(dir) == ["access 1"]
      # The next test's connection is a new client.
      File.touch!(Path.join(dir, "forget"))
      assert HobSecureStore.get("token") == {:error, :locked}
    end

    test "a question that nobody answers ends in :timeout, and the next call works", %{dir: dir} do
      :ok = HobSecureStore.put("token", @secret)
      File.write!(Path.join(dir, "answer"), "wait")
      Application.put_env(:hob_secure_store, :timeout, 300)
      assert HobSecureStore.delete("token") == {:error, :timeout}
      assert dialogs(dir) == ["delete"]

      File.write!(Path.join(dir, "answer"), "allow")
      Application.delete_env(:hob_secure_store, :timeout)
      assert HobSecureStore.unlock() == :ok
      assert HobSecureStore.get("token") == {:ok, @secret}
    end

    test "the self-test passes, and leaves nothing behind", %{dir: dir} do
      assert HobSecureStore.SelfTest.run(%{platform: :linux}) == :pass
      File.touch!(Path.join(dir, "forget"))
      assert HobSecureStore.unlock() == :ok
      assert dialogs(dir) == ["delete"]
    end
  end

  describe "a store like KeePassXC that was started again" do
    @describetag keyring: "reopened"

    test "takes a value as the first thing it is asked", %{dir: dir} do
      assert HobSecureStore.put("before", "x") == :ok
      stop_store()
      start_store("/usr/bin/python3 test/keyring/fake_keepassxc.py")

      assert HobSecureStore.put("token", @secret) == :ok
      assert HobSecureStore.get("token") == {:ok, @secret}
      assert dialogs(dir) == []
    end
  end

  describe "a locked keyring" do
    @describetag keyring: "locked"

    test "is an error, at once, and nothing is written elsewhere", %{dir: dir} do
      assert_refused({:error, :locked}, dir)
      assert HobSecureStore.SelfTest.run(%{platform: :linux}) == {:skip, :needs_user}

      # There is nothing in this session that could show the question.
      assert HobSecureStore.unlock() == {:error, :permission_denied}
    end
  end

  describe "a session without a keyring" do
    @describetag keyring: "missing"

    test "is an error, at once, and nothing is written elsewhere", %{dir: dir} do
      assert_refused({:error, :secure_store_unavailable}, dir)
      assert HobSecureStore.unlock() == {:error, :secure_store_unavailable}

      assert {:skip, "no Secret Service" <> _rest} =
               HobSecureStore.SelfTest.run(%{platform: :linux})
    end
  end

  describe "a session bus that accepts a connection and says nothing" do
    @describetag keyring: "silent"

    test "is an error when the time is up" do
      listener = listen()
      Application.put_env(:hob_secure_store, :timeout, 200)

      {time, result} = :timer.tc(fn -> HobSecureStore.get("token") end, :millisecond)
      assert result == {:error, :timeout}
      assert time in 200..2_000

      # Nothing arrives later, in a mailbox that may be a window's.
      refute_receive _late, 1_000
      :ok = :gen_tcp.close(listener)
    end

    test "doesn't hold up the file calls of the rest of the app" do
      listener = listen()
      Application.put_env(:hob_secure_store, :timeout, 3_000)
      waiting = 2 * :erlang.system_info(:dirty_io_schedulers)
      calls = for _n <- 1..waiting, do: Task.async(fn -> HobSecureStore.get("token") end)

      # Each has connected, so each is in the middle of its call.
      for _n <- 1..waiting, do: {:ok, _socket} = :gen_tcp.accept(listener, 2_000)
      {time, {:ok, _stat}} = :timer.tc(fn -> File.stat(".") end, :millisecond)
      assert time < 1_000

      assert calls |> Task.await_many() |> Enum.uniq() == [{:error, :timeout}]
      :ok = :gen_tcp.close(listener)
    end
  end

  defp listen do
    "unix:path=" <> path = System.fetch_env!("DBUS_SESSION_BUS_ADDRESS")
    File.rm(path)
    {:ok, listener} = :gen_tcp.listen(0, [:local, ifaddr: {:local, path}, backlog: 100])
    listener
  end

  defp stop_store do
    {_, 0} = System.cmd("kill", [System.fetch_env!("HOB_KEYRING_STORE")])
    wait_until_gone()
  end

  defp start_store(command) do
    {pid, 0} = System.cmd("sh", ["-c", command <> " >/dev/null 2>&1 & echo $!"])
    on_exit(fn -> System.cmd("kill", [String.trim(pid)]) end)
    {_, 0} = System.cmd("gdbus", ~w(wait --session --timeout 20 org.freedesktop.secrets))
  end

  defp wait_until_gone do
    owned = ~w(call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus
               --method org.freedesktop.DBus.NameHasOwner org.freedesktop.secrets)

    {answer, 0} = System.cmd("gdbus", owned)
    if answer =~ "true", do: wait_until_gone()
  end

  defp dialogs(dir) do
    case File.read(Path.join(dir, "dialogs")) do
      {:ok, text} -> String.split(text, "\n", trim: true)
      {:error, :enoent} -> []
    end
  end

  defp service_call(method, arguments) do
    target =
      ~w(call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets)

    System.cmd(
      "gdbus",
      target ++ ["--method", "org.freedesktop.Secret.Service." <> method | arguments]
    )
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
