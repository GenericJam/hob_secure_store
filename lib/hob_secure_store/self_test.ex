defmodule HobSecureStore.SelfTest do
  @moduledoc """
  Stores a value in the system's store, reads it back and deletes it, under a new key each time.

  Follows `Hob.Plugin.SelfTest`. It doesn't say `@behaviour`, because this package doesn't depend
  on hob.
  """

  alias HobSecureStore.Native

  @value <<"self-test", 0, 255>>

  # hob stops a self-test after 30 seconds, and this makes four calls.
  @timeout 6_000

  @doc "Proves that the system's store works, or says why that can't be checked here."
  @spec run(%{platform: :linux | :macos | :windows}) ::
          :pass | {:fail, String.t()} | {:skip, :needs_user | String.t()}
  def run(%{platform: platform}) do
    if Native.loaded?() do
      key = "self-test." <> Base.encode16(:crypto.strong_rand_bytes(8))
      put = Native.put(key, @value, @timeout, platform)
      get = if put == :ok, do: Native.get(key, @timeout), else: :not_tried
      # Whatever the others said, so that nothing stays behind.
      delete = Native.delete(key, @timeout)

      with :ok <- expect(put, :ok, "put", platform),
           :ok <- expect(get, {:ok, @value}, "get", platform),
           :ok <- expect(delete, :ok, "delete", platform),
           :ok <- expect(Native.get(key, @timeout), :error, "get after delete", platform) do
        :pass
      end
    else
      {:fail, "the native library didn't load; the log says why"}
    end
  end

  defp expect(expected, expected, _step, _platform), do: :ok

  # Something is waiting for the person, or needs them first.
  defp expect({:error, reason}, _expected, _step, _platform) when reason in [:locked, :timeout],
    do: {:skip, :needs_user}

  # macOS and Windows always have a store. A Linux machine may not.
  defp expect({:error, :secure_store_unavailable}, _expected, _step, :linux),
    do: {:skip, "no Secret Service is running, or it has no default keyring"}

  defp expect(other, _expected, step, platform),
    do: {:fail, "#{step} on #{platform} answered #{inspect(other)}"}
end
