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
    FrameFocus.claim(:event, :a, server: server)
    FrameFocus.release(:event, :a, 10, notifier(self()), server: server)
    assert_receive :released, 500
  end

  test "ignores the release of a frame that no longer holds the key", %{server: server} do
    FrameFocus.claim(:event, :a, server: server)
    FrameFocus.claim(:event, :b, server: server)
    FrameFocus.release(:event, :a, 10, notifier(self()), server: server)
    refute_receive :released, 100
  end

  test "a claim made during the delay cancels the release", %{server: server} do
    FrameFocus.claim(:event, :a, server: server)
    FrameFocus.release(:event, :a, 50, notifier(self()), server: server)
    FrameFocus.claim(:event, :b, server: server)
    refute_receive :released, 150

    FrameFocus.claim(:event, :a, server: server)
    FrameFocus.release(:event, :a, 50, notifier(self()), server: server)
    FrameFocus.claim(:event, :a2, server: server)
    refute_receive :released, 150
  end

  test "keys are independent", %{server: server} do
    FrameFocus.claim(:one, :a, server: server)
    FrameFocus.claim(:two, :b, server: server)
    FrameFocus.release(:one, :a, 10, notifier(self()), server: server)
    assert_receive :released, 500
  end

  test "the end of the owner process acts as a release", %{server: server} do
    owner = spawn(fn -> Process.sleep(:infinity) end)
    on_down = {10, notifier(self())}
    FrameFocus.claim(:event, :a, server: server, owner: owner, on_down: on_down)
    refute_receive :released, 100

    Process.exit(owner, :kill)
    assert_receive :released, 500
  end

  test "a frame displayed after the owner ended keeps the key", %{server: server} do
    owner = spawn(fn -> Process.sleep(:infinity) end)
    on_down = {80, notifier(self())}
    FrameFocus.claim(:event, :a, server: server, owner: owner, on_down: on_down)
    Process.exit(owner, :kill)
    Process.sleep(20)
    FrameFocus.claim(:event, :b, server: server)
    refute_receive :released, 200
  end

  test "the end of a frame that no longer holds the key changes nothing", %{server: server} do
    owner = spawn(fn -> Process.sleep(:infinity) end)
    on_down = {10, notifier(self())}
    FrameFocus.claim(:event, :a, server: server, owner: owner, on_down: on_down)
    FrameFocus.claim(:event, :b, server: server)
    Process.exit(owner, :kill)
    refute_receive :released, 100
  end
end
