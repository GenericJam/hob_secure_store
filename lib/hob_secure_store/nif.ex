defmodule HobSecureStore.NIF do
  @moduledoc false
  # Each function returns at once, and later sends its answer to `caller`: a result of
  # `HobSecureStore`'s functions, and nothing around it.

  use Rustler, otp_app: :hob_secure_store, crate: "hob_secure_store_nif"

  @spec store_get(pid(), String.t(), String.t(), pos_integer()) :: :ok
  def store_get(_caller, _service, _id, _timeout), do: :erlang.nif_error(:nif_not_loaded)

  @spec store_put(pid(), String.t(), String.t(), pos_integer(), binary()) :: :ok
  def store_put(_caller, _service, _id, _timeout, _value), do: :erlang.nif_error(:nif_not_loaded)

  @spec store_delete(pid(), String.t(), String.t(), pos_integer()) :: :ok
  def store_delete(_caller, _service, _id, _timeout), do: :erlang.nif_error(:nif_not_loaded)

  @spec store_unlock(pid(), String.t(), pos_integer()) :: :ok
  def store_unlock(_caller, _service, _timeout), do: :erlang.nif_error(:nif_not_loaded)
end
