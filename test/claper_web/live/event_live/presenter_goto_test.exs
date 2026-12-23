defmodule ClaperWeb.EventLive.PresenterGotoTest do
  use ClaperWeb.ConnCase

  import Phoenix.LiveViewTest
  import Claper.{AccountsFixtures, EventsFixtures, PollsFixtures, PresentationsFixtures}

  alias Claper.Presentations

  setup [:register_and_log_in_user]

  setup %{user: user} do
    presentation_file = presentation_file_fixture(%{user: user, length: 2}, [:event])
    state = presentation_state_fixture(%{presentation_file: presentation_file, position: 0})

    poll_fixture(%{
      presentation_file_id: presentation_file.id,
      position: 1,
      title: "Second question"
    })

    %{event: presentation_file.event, presentation_file: presentation_file, state: state}
  end

  test "changes the page once and updates connected attendees", context do
    %{conn: conn, event: event, presentation_file: presentation_file, state: state} = context
    Phoenix.PubSub.subscribe(Claper.PubSub, "event:#{event.uuid}")
    Presentations.subscribe(presentation_file.id)
    {:ok, attendee, _html} = live(build_conn(), ~p"/e/#{event.code}")
    {:ok, presenter, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=1")

    assert position(presentation_file) == 0
    render_hook(presenter, "goto", %{})
    assert position(presentation_file) == 1
    assert_receive {:page_changed, 1}
    assert_receive {:state_updated, %{position: 1}}
    assert render(attendee) =~ "Second question"
    assert has_element?(presenter, "#poll.opacity-100", "Second question")

    {:ok, _state} = Presentations.change_page(event, state, 0)
    assert_receive {:page_changed, 0}
    assert_receive {:state_updated, %{position: 0}}
    render_hook(presenter, "goto", %{})
    assert position(presentation_file) == 0
    refute_received {:page_changed, 1}
  end

  test "a facilitator can open the manager and use goto to update connected attendees", %{
    event: event,
    presentation_file: presentation_file,
    state: state
  } do
    facilitator = user_fixture()
    leader = activity_leader_fixture(%{event: event, user: facilitator})
    conn = log_in_user(build_conn(), facilitator)

    Phoenix.PubSub.subscribe(Claper.PubSub, "event:#{event.uuid}")
    Presentations.subscribe(presentation_file.id)
    {:ok, _manager, _html} = live(conn, ~p"/e/#{event.code}/manage")
    {:ok, attendee, _html} = live(build_conn(), ~p"/e/#{event.code}")
    {:ok, presenter, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=1")

    assert position(presentation_file) == 0
    render_hook(presenter, "goto", %{})
    assert position(presentation_file) == 1
    assert_receive {:page_changed, 1}
    assert_receive {:state_updated, %{position: 1}}
    assert render(attendee) =~ "Second question"
    assert has_element?(presenter, "#poll.opacity-100", "Second question")

    {:ok, _} = Presentations.change_page(event, state, 0)
    assert_receive {:page_changed, 0}
    assert_receive {:state_updated, %{position: 0}}
    render_hook(presenter, "goto_visible", %{})
    assert_receive {:page_changed, 1}
    assert_receive {:state_updated, %{position: 1}}

    Claper.Repo.delete!(leader)
    {:ok, _} = Presentations.change_page(event, state, 0)
    assert_receive {:page_changed, 0}
    assert_receive {:state_updated, %{position: 0}}
    render_hook(presenter, "goto_visible", %{})
    assert position(presentation_file) == 0
    refute_received {:page_changed, _}
    refute_received {:state_updated, _}
  end

  test "reapplies each embedded frame's URL position without reloading or rebroadcasting",
       %{conn: conn, event: event, presentation_file: presentation_file} do
    Phoenix.PubSub.subscribe(Claper.PubSub, "event:#{event.uuid}")
    Presentations.subscribe(presentation_file.id)
    {:ok, attendee, _html} = live(build_conn(), ~p"/e/#{event.code}")
    {:ok, first, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=0")
    {:ok, second, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=1")
    assert has_element?(first, "#presenter[data-goto-on-visible]")
    render_hook(first, "goto", %{})
    render_hook(second, "goto", %{})
    assert_receive {:page_changed, 1}
    assert_receive {:state_updated, %{position: 1}}
    assert render(attendee) =~ "Second question"

    render_hook(first, "goto_visible", %{"position" => 1})
    assert_receive {:page_changed, 0}
    assert_receive {:state_updated, %{position: 0}}
    refute render(attendee) =~ "Second question"

    render_hook(second, "goto_visible", %{})
    assert_receive {:page_changed, 1}
    assert_receive {:state_updated, %{position: 1}}
    assert render(attendee) =~ "Second question"

    render_hook(second, "goto_visible", %{})
    assert position(presentation_file) == 1
    refute_received {:page_changed, _}
    refute_received {:state_updated, _}
  end

  test "does not broadcast for the current position, missing values, or invalid values",
       context do
    %{conn: conn, event: event, presentation_file: presentation_file} = context
    Phoenix.PubSub.subscribe(Claper.PubSub, "event:#{event.uuid}")
    Presentations.subscribe(presentation_file.id)
    path = ~p"/e/#{event.code}/presenter"

    for query <- ["", "?goto=0", "?goto=-1", "?goto=1.5", "?goto=abc", "?goto=2147483648"] do
      {:ok, presenter, _html} = live(conn, path <> query)
      render_hook(presenter, "goto", %{})
      assert position(presentation_file) == 0
    end

    for query <- ["?goto=1", "?iframe=1", "?iframe=1&goto=-1"] do
      {:ok, presenter, _html} = live(conn, path <> query)
      refute has_element?(presenter, "#presenter[data-goto-on-visible]")
      render_hook(presenter, "goto_visible", %{"position" => 1})
      assert position(presentation_file) == 0
    end

    refute_received {:page_changed, _}
    refute_received {:state_updated, _}
  end

  test "keeps the slide image out of sight until the embedded question shows", context do
    %{conn: conn, event: event, state: state} = context
    path = ~p"/e/#{event.code}/presenter?iframe=1&goto=1"

    assert html_response(get(conn, path), 200) =~ ~s(id="current-slide")
    {:ok, presenter, _html} = live(conn, path)

    assert has_element?(presenter, "#current-slide.invisible")
    refute has_element?(presenter, "#poll")

    render_hook(presenter, "goto", %{})
    assert has_element?(presenter, "#current-slide.invisible")
    assert has_element?(presenter, "#poll.opacity-100 .poll-options")
    assert has_element?(presenter, "#poll > div[style*='--poll-count: 2']")
    assert has_element?(presenter, "#presenter[data-fit-frame]")
    refute has_element?(presenter, "#poll[data-hide-title]")
    assert has_element?(presenter, "#poll .poll-badge .poll-badge-count", "0 votes")

    {:ok, _state} = Presentations.change_page(event, state, 0)
    assert has_element?(presenter, "#current-slide.invisible")
    refute has_element?(presenter, "#poll.opacity-100")
  end

  test "an embedded frame can leave the question to the slide", %{conn: conn, event: event} do
    {:ok, presenter, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=1&title=0")
    render_hook(presenter, "goto", %{})

    assert has_element?(presenter, "#poll[data-hide-title] p", "Second question")
  end

  test "the regular presenter keeps its slide and poll markup", %{conn: conn, event: event} do
    {:ok, presenter, _html} = live(conn, ~p"/e/#{event.code}/presenter?goto=1&title=0")
    render_hook(presenter, "goto", %{})

    assert has_element?(presenter, "#poll", "Second question")
    refute has_element?(presenter, "#poll .poll-badge")
    refute has_element?(presenter, "#poll .poll-options")
    refute has_element?(presenter, "#slides .invisible")
    refute has_element?(presenter, "#poll[data-hide-title]")
    refute has_element?(presenter, "#presenter[data-fit-frame]")
  end

  test "a join screen opened with idle=1 parks attendees until the next activity", context do
    %{conn: conn, event: event, presentation_file: presentation_file, state: state} = context
    {:ok, _state} = Presentations.change_page(event, state, 1)
    {:ok, attendee, html} = live(build_conn(), ~p"/e/#{event.code}")
    assert html =~ "Second question"

    {:ok, join, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&screen=join&idle=1")
    assert has_element?(join, "#presenter[phx-hook=JoinScreen][data-goto-on-visible]")
    assert has_element?(join, "#joinScreen.opacity-100 #qr[data-code=\"#{event.code}\"]")
    assert position(presentation_file) == 1

    render_hook(join, "goto", %{})
    assert position(presentation_file) == 2
    refute render(attendee) =~ "Second question"
    assert has_element?(join, "#joinScreen.opacity-100 #qr")

    {:ok, presenter, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=1")
    Phoenix.PubSub.subscribe(Claper.PubSub, "event:#{event.uuid}")
    render_hook(presenter, "goto", %{})
    assert position(presentation_file) == 1
    assert_receive {:page_changed, 1}
    assert render(attendee) =~ "Second question"

    render_hook(join, "goto_visible", %{})
    assert position(presentation_file) == 2
    refute render(attendee) =~ "Second question"
  end

  test "the waiting position skips a position that holds an active interaction", context do
    %{conn: conn, event: event, presentation_file: presentation_file} = context
    poll_fixture(%{presentation_file_id: presentation_file.id, position: 2, title: "Extra"})

    {:ok, join, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&screen=join&idle=1")
    render_hook(join, "goto", %{})
    assert position(presentation_file) == 3
  end

  describe "a frame opened with idle=1" do
    setup do
      Application.put_env(:claper, :frame_idle_delay, 20)
      on_exit(fn -> Application.delete_env(:claper, :frame_idle_delay) end)
    end

    test "parks attendees after it leaves the screen", context do
      %{conn: conn, event: event, presentation_file: presentation_file} = context
      {:ok, attendee, _html} = live(build_conn(), ~p"/e/#{event.code}")
      {:ok, frame, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=1&idle=1")

      render_hook(frame, "goto_hidden", %{})
      Process.sleep(120)
      assert position(presentation_file) == 0

      render_hook(frame, "goto", %{})
      assert render(attendee) =~ "Second question"
      render_hook(frame, "goto_hidden", %{})
      Process.sleep(120)
      assert position(presentation_file) == 2
      refute render(attendee) =~ "Second question"

      render_hook(frame, "goto_visible", %{})
      assert position(presentation_file) == 1
      assert render(attendee) =~ "Second question"
    end

    test "keeps the question when another frame shows the same position", context do
      %{conn: conn, event: event, presentation_file: presentation_file} = context
      {:ok, question, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=1&idle=1")
      {:ok, results, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=1&idle=1")

      render_hook(question, "goto", %{})
      render_hook(question, "goto_hidden", %{})
      render_hook(results, "goto", %{})
      Process.sleep(120)
      assert position(presentation_file) == 1

      render_hook(question, "goto", %{})
      render_hook(results, "goto", %{})
      render_hook(question, "goto_hidden", %{})
      Process.sleep(120)
      assert position(presentation_file) == 1

      render_hook(results, "goto_hidden", %{})
      Process.sleep(120)
      assert position(presentation_file) == 2
    end

    test "a frame without idle=1 leaves the session where it is", context do
      %{conn: conn, event: event, presentation_file: presentation_file} = context
      {:ok, frame, _html} = live(conn, ~p"/e/#{event.code}/presenter?iframe=1&goto=1")

      render_hook(frame, "goto", %{})
      render_hook(frame, "goto_hidden", %{})
      Process.sleep(120)
      assert position(presentation_file) == 1
    end
  end

  test "does not change the page for a user outside the event", %{
    event: event,
    presentation_file: presentation_file
  } do
    conn = log_in_user(build_conn(), user_fixture())
    assert {:error, {:redirect, %{to: "/"}}} = live(conn, ~p"/e/#{event.code}/presenter?goto=1")
    assert position(presentation_file) == 0
  end

  defp position(presentation_file) do
    Presentations.get_presentation_file!(presentation_file.id, [:presentation_state]).presentation_state.position
  end
end
