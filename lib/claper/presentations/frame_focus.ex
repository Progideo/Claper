defmodule Claper.Presentations.FrameFocus do
  @moduledoc """
  Remembers which embedded frame last displayed an activity for an event.

  A slideshow shows one frame at a time, but the frames report independently
  and their messages can arrive in any order. A frame claims the event when it
  is displayed and releases it when it leaves the screen. The release only
  takes effect after a delay, and only if no frame claimed the event in the
  meantime: going from one activity to another, or from a question to its
  results, never runs the release of the frame that was left.

  A host may also close a frame without any notice. A claim can therefore name
  its owner process and what to run some time after that process ends, under
  the same rule.
  """
  use GenServer

  def start_link(opts) do
    GenServer.start_link(__MODULE__, nil, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Marks `token` as the frame on screen for `key` and drops any pending release.

  Options: `:owner` and `:on_down`, a `{delay, fun}` pair run as a release when
  the owner process ends while it still holds the key, and `:server`.
  """
  def claim(key, token, opts \\ []) do
    owner = if opts[:on_down], do: opts[:owner]
    GenServer.cast(opts[:server] || __MODULE__, {:claim, key, token, owner, opts[:on_down]})
  end

  @doc """
  Runs `fun` after `delay` milliseconds if `token` still holds `key` then.

  Does nothing when another frame holds the key.
  """
  def release(key, token, delay, fun, opts \\ [])
      when is_integer(delay) and delay >= 0 and is_function(fun, 0) do
    GenServer.cast(opts[:server] || __MODULE__, {:release, key, token, delay, fun})
  end

  @impl true
  def init(nil), do: {:ok, %{}}

  @impl true
  def handle_cast({:claim, key, token, owner, on_down}, state) do
    forget(state[key])
    monitor = if is_pid(owner), do: Process.monitor(owner)
    entry = %{token: token, timer: nil, fun: nil, monitor: monitor, on_down: on_down}
    {:noreply, Map.put(state, key, entry)}
  end

  def handle_cast({:release, key, token, delay, fun}, state) do
    case state[key] do
      %{token: ^token} = entry ->
        {:noreply, Map.put(state, key, schedule(entry, key, delay, fun))}

      _ ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:released, key, token}, state) do
    case state[key] do
      %{token: ^token, fun: fun} = entry when is_function(fun, 0) ->
        forget(entry)
        Task.Supervisor.start_child(Claper.TaskSupervisor, fun)
        {:noreply, Map.delete(state, key)}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, monitor, :process, _pid, _reason}, state) do
    case Enum.find(state, fn {_key, entry} -> entry.monitor == monitor end) do
      {key, %{on_down: {delay, fun}, timer: nil} = entry} ->
        {:noreply, Map.put(state, key, schedule(entry, key, delay, fun))}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp schedule(entry, key, delay, fun) do
    cancel_timer(entry)
    timer = Process.send_after(self(), {:released, key, entry.token}, delay)
    %{entry | timer: timer, fun: fun}
  end

  defp forget(nil), do: :ok

  defp forget(entry) do
    cancel_timer(entry)
    if entry.monitor, do: Process.demonitor(entry.monitor, [:flush])
    :ok
  end

  defp cancel_timer(%{timer: timer}) when is_reference(timer), do: Process.cancel_timer(timer)
  defp cancel_timer(_), do: :ok
end
