defmodule HobSecureStore.TestSupport.Generators do
  @moduledoc """
  Services, keys and values. Services and keys are often made of the same few pieces, so that two
  different pairs often join up to the same text.
  """

  import StreamData

  @doc "An app's identifier."
  @spec service() :: StreamData.t(String.t())
  def service, do: pieces(["a", "b", ".", "app", "App", "com.example.app"])

  @doc "Any key: mostly odd ones."
  @spec key() :: StreamData.t(String.t())
  def key do
    one_of([
      pieces(["a", "A", "b", ".", "/", "app", "\0", " ", "ключ"]),
      string(:utf8, min_length: 1)
    ])
  end

  @doc """
  A service and a key, twice. Half the time both pairs are the same text, cut in different places.
  """
  @spec two_entries() :: StreamData.t({{String.t(), String.t()}, {String.t(), String.t()}})
  def two_entries do
    cut =
      bind(string(?a..?c, min_length: 3, max_length: 20), fn text ->
        cut = map(integer(1..(byte_size(text) - 1)), &String.split_at(text, &1))
        tuple({cut, cut})
      end)

    [cut, {{service(), key()}, {service(), key()}}]
    |> one_of()
    |> filter(fn {one, other} -> one != other end)
  end

  @doc "Any value, including an empty one and ones that aren't text."
  @spec value() :: StreamData.t(binary())
  def value, do: one_of([binary(), string(:printable), member_of(["", <<0>>, <<255, 0, 254>>])])

  defp pieces(pieces) do
    pieces |> member_of() |> list_of(min_length: 1, max_length: 4) |> map(&Enum.join/1)
  end
end
