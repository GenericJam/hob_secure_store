defmodule HobSecureStore.NIF do
  @moduledoc false

  use Rustler, otp_app: :hob_secure_store, crate: "hob_secure_store_nif"

  @type failure :: {:error, HobSecureStore.reason()}

  @spec store_get(String.t(), String.t(), pos_integer()) :: {:ok, binary()} | :error | failure()
  def store_get(_service, _id, _timeout), do: :erlang.nif_error(:nif_not_loaded)

  @spec store_put(String.t(), String.t(), pos_integer(), binary()) :: :ok | failure()
  def store_put(_service, _id, _timeout, _value), do: :erlang.nif_error(:nif_not_loaded)

  @spec store_delete(String.t(), String.t(), pos_integer()) :: :ok | failure()
  def store_delete(_service, _id, _timeout), do: :erlang.nif_error(:nif_not_loaded)
end
