defmodule HobSecureStore.SelfTest do
  @moduledoc """
  Stores a value in the system's store, reads it back and deletes it, under a new key each time.

  Follows `Hob.Plugin.SelfTest`. It doesn't say `@behaviour`, because this package doesn't depend
  on hob.
  """

  alias HobSecureStore.Native

  @value <<"self-test", 0, 255>>

  @doc "Proves that the system's store works, or says why that can't be checked here."
  @spec run(%{platform: :linux | :macos | :windows}) ::
          :pass | {:fail, String.t()} | {:skip, :needs_user | String.t()}
  def run(%{platform: platform}) do
    if Native.loaded?() do
      key = "self-test." <> Base.encode16(:crypto.strong_rand_bytes(8))

      with :ok <- expect(Native.put(key, @value), :ok, "put", platform) do
        stored = expect(Native.get(key), {:ok, @value}, "get", platform)
        # Whatever get said, so that nothing stays behind.
        deleted = expect(Native.delete(key), :ok, "delete", platform)

        with :ok <- stored,
             :ok <- deleted,
             :ok <- expect(Native.get(key), :error, "get after delete", platform),
             do: :pass
      end
    else
      {:fail, "the native library didn't load; the log says why"}
    end
  end

  defp expect(expected, expected, _step, _platform), do: :ok
  defp expect({:error, :locked}, _expected, _step, _platform), do: {:skip, :needs_user}

  # macOS and Windows always have a store. A Linux machine may not.
  defp expect({:error, :secure_store_unavailable}, _expected, _step, :linux),
    do: {:skip, "no Secret Service is running, or it has no default keyring"}

  defp expect(other, _expected, step, platform),
    do: {:fail, "#{step} on #{platform} answered #{inspect(other)}"}
end
