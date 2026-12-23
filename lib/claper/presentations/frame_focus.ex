defmodule Claper.Presentations.FrameFocus do
  @moduledoc """
  Remembers which embedded frame last displayed an activity for an event.

  A slideshow shows one frame at a time, but the frames report independently
  and their messages can arrive in any order. A frame claims the event when it
  is displayed and releases it when it leaves the screen. The release only
  takes effect after a delay, and only if no frame claimed the event in the
  meantime: going from one activity to another, or from a question to its
  results, never runs the release of the frame that was left.
  """
  use GenServer

  def start_link(opts) do
    GenServer.start_link(__MODULE__, nil, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Marks `token` as the frame on screen for `key` and drops any pending release."
  def claim(server \\ __MODULE__, key, token), do: GenServer.cast(server, {:claim, key, token})

  @doc """
  Runs `fun` after `delay` milliseconds if `token` still holds `key` then.

  Does nothing when another frame holds the key.
  """
  def release(server \\ __MODULE__, key, token, delay, fun)
      when is_integer(delay) and delay >= 0 and is_function(fun, 0) do
    GenServer.cast(server, {:release, key, token, delay, fun})
  end

  @impl true
  def init(nil), do: {:ok, %{}}

  @impl true
  def handle_cast({:claim, key, token}, state) do
    cancel(state[key])
    {:noreply, Map.put(state, key, %{token: token, timer: nil, fun: nil})}
  end

  def handle_cast({:release, key, token, delay, fun}, state) do
    case state[key] do
      %{token: ^token} = entry ->
        cancel(entry)
        timer = Process.send_after(self(), {:released, key, token}, delay)
        {:noreply, Map.put(state, key, %{entry | timer: timer, fun: fun})}

      _ ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:released, key, token}, state) do
    case state[key] do
      %{token: ^token, fun: fun} when is_function(fun, 0) ->
        Task.Supervisor.start_child(Claper.TaskSupervisor, fun)
        {:noreply, Map.delete(state, key)}

      _ ->
        {:noreply, state}
    end
  end

  defp cancel(%{timer: timer}) when is_reference(timer), do: Process.cancel_timer(timer)
  defp cancel(_), do: :ok
end
