defmodule Claper.Presentations.FrameFocusTest do
  use ExUnit.Case, async: true

  alias Claper.Presentations.FrameFocus

  setup do
    %{server: start_supervised!({FrameFocus, name: :frame_focus_test})}
  end

  defp notifier(test) do
    fn -> send(test, :released) end
  end

  test "runs the release of the frame that holds the key", %{server: server} do
    FrameFocus.claim(server, :event, :a)
    FrameFocus.release(server, :event, :a, 10, notifier(self()))
    assert_receive :released, 500
  end

  test "ignores the release of a frame that no longer holds the key", %{server: server} do
    FrameFocus.claim(server, :event, :a)
    FrameFocus.claim(server, :event, :b)
    FrameFocus.release(server, :event, :a, 10, notifier(self()))
    refute_receive :released, 100
  end

  test "a claim made during the delay cancels the release", %{server: server} do
    FrameFocus.claim(server, :event, :a)
    FrameFocus.release(server, :event, :a, 50, notifier(self()))
    FrameFocus.claim(server, :event, :b)
    refute_receive :released, 150

    FrameFocus.claim(server, :event, :a)
    FrameFocus.release(server, :event, :a, 50, notifier(self()))
    FrameFocus.claim(server, :event, :a2)
    refute_receive :released, 150
  end

  test "keys are independent", %{server: server} do
    FrameFocus.claim(server, :one, :a)
    FrameFocus.claim(server, :two, :b)
    FrameFocus.release(server, :one, :a, 10, notifier(self()))
    assert_receive :released, 500
  end
end
