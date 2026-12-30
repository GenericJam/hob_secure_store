defmodule Hob.Native do
  @moduledoc """
  The one seam between hob's Elixir and the native side.

  Each window has its own queue of native events. When a window's queue goes from empty to
  not empty, the process that opened it receives `{:hob_events, window_id}`, once. `drain/1`
  takes everything queued and arms the next notice; an event that arrives during a drain
  causes another. A tree given to `update/2` counts as rendered after every event drained so
  far for that window, so a window's process must handle all it drained before it renders.
  """

  @type window_id :: pos_integer()
  @type tree :: term()
  @type event :: {atom(), term()} | {atom(), term(), term()}

  @doc "Opens a window showing `tree`; `notify` gets its `{:hob_events, window_id}` messages."
  @callback open(window_id(), options :: map(), tree(), notify :: pid()) :: :ok | {:error, term()}

  @doc "Replaces the window's tree."
  @callback update(window_id(), tree()) :: :ok | {:error, term()}

  @doc "Takes the window's queued events, oldest first."
  @callback drain(window_id()) :: {:ok, [event()]} | {:error, term()}

  @doc "Closes the window; its queued events are dropped."
  @callback close(window_id()) :: :ok | {:error, term()}
end
