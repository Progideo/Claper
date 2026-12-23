defmodule ClaperWeb.EventLive.Presenter do
  use ClaperWeb, :live_view

  alias ClaperWeb.Presence
  alias Claper.Embeds.Embed
  alias Claper.Polls.Poll
  alias Claper.Forms.Form
  alias Claper.Quizzes.Quiz
  alias Claper.WordClouds.WordCloud
  alias Claper.Presentations
  alias Claper.Presentations.FrameFocus
  alias Claper.Interactions
  alias Claper.Transcriptions

  @impl true
  def mount(%{"code" => code} = params, session, socket) do
    with %{"locale" => locale} <- session do
      Gettext.put_locale(ClaperWeb.Gettext, locale)
    end

    event =
      Claper.Events.get_event_with_code(code, [
        :user,
        presentation_file: [:polls, :presentation_state]
      ])

    if is_nil(event) || not leader?(socket, event) do
      {:ok,
       socket
       |> put_flash(:error, gettext("Event doesn't exist"))
       |> redirect(to: "/")}
    else
      iframe = not is_nil(params["iframe"])
      join_only = iframe and params["screen"] == "join"

      if connected?(socket) and not join_only do
        Claper.Events.Event.subscribe(event.uuid)
        Claper.Presentations.subscribe(event.presentation_file.id)
        Claper.Events.record_event_activity(event)
      end

      endpoint_config = Application.get_env(:claper, ClaperWeb.Endpoint)[:url]
      port = endpoint_config[:port]
      scheme = endpoint_config[:scheme]
      host = endpoint_config[:host]
      path = endpoint_config[:path]

      default_ports = [80, 443]
      port_suffix = if port in default_ports, do: "", else: ":" <> Integer.to_string(port)

      host = "#{scheme}://#{host}#{port_suffix}/#{path}"

      transcription_config =
        Transcriptions.get_transcription_config(event.presentation_file.id)

      socket =
        socket
        |> assign(:attendees_nb, 1)
        |> assign(
          :host,
          host
        )
        |> assign(:event, event)
        |> assign(:iframe, iframe)
        |> assign(:join_only, join_only)
        |> assign_frame_options(params)
        |> assign_goto(params["goto"], event)
        |> assign(:state, event.presentation_file.presentation_state)
        |> assign(:posts, list_posts(socket, event.uuid))
        |> assign(:pinned_posts, list_pinned_posts(socket, event.uuid))
        |> assign(:show_only_pinned, event.presentation_file.presentation_state.show_only_pinned)
        |> assign(:reacts, [])
        |> assign(:transcription_text, "")
        |> assign(:transcription_config, transcription_config)
        |> poll_at_position
        |> form_at_position
        |> embed_at_position
        |> quiz_at_position
        |> word_cloud_at_position

      {:ok, socket, temporary_assigns: []}
    end
  end

  defp update_post_in_list(posts, updated_post) do
    Enum.map(posts, fn post ->
      if post.id == updated_post.id, do: updated_post, else: post
    end)
  end

  defp presenter_reply_count(assigns) do
    ~H"""
    <p class={[
      "font-semibold text-gray-500",
      if(@iframe, do: "mt-2 text-xs", else: "mt-4 text-base")
    ]}>
      {ngettext("%{count} reply", "%{count} replies", @count)}
    </p>
    """
  end

  # Options of an embedded frame: `idle=1` parks the session (on display for a
  # join screen, after leaving the screen for an activity) and `title=0` leaves
  # the question to the slide.
  defp assign_frame_options(socket, params) do
    %{iframe: iframe, join_only: join_only} = socket.assigns
    idle = iframe and params["idle"] == "1"

    assign(socket,
      join_idle: idle and join_only,
      leave_idle: idle and not join_only,
      focus_token: nil,
      hide_title: iframe and params["title"] == "0"
    )
  end

  # The embedded join screen shows the address without its scheme, on a line
  # of its own that never breaks.
  defp join_instruction(host) do
    address = host |> String.replace(~r{^https?://}, "") |> String.trim_trailing("/")
    marker = "__JOIN_URL__"

    gettext("Or go to %{url} and use the code:", url: marker)
    |> Phoenix.HTML.html_escape()
    |> Phoenix.HTML.safe_to_string()
    |> String.replace(marker, ~s(<b class="join-url">#{escape(address)}</b>))
    |> Phoenix.HTML.raw()
  end

  defp escape(text), do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

  defp assign_goto(socket, value, event) do
    goto =
      cond do
        socket.assigns.join_idle -> idle_position(event)
        socket.assigns.join_only -> nil
        true -> goto_position(value, event)
      end

    first_mount = get_connect_params(socket)["_mounts"] in [nil, 0]
    targets_slide = socket.assigns.iframe and first_mount and not socket.assigns.join_only

    assign(socket,
      goto_position: goto,
      initial_iframe_position: if(targets_slide, do: goto),
      goto_used: false
    )
  end

  defp iframe_slide_url(presentation, position) when is_integer(position) and position >= 0 do
    presentation |> Presentations.get_slide_urls() |> Enum.at(position)
  end

  defp iframe_slide_url(_, _), do: nil

  # An embedded frame that targets a position shows the interaction of that
  # position only. The shared results-display setting applies everywhere else.
  defp interaction_visible?(%{iframe: true, goto_position: goto, state: state})
       when is_integer(goto),
       do: goto == state.position

  defp interaction_visible?(%{state: state}), do: state.poll_visible

  # The slide image of a targeted frame would otherwise flash before the
  # interaction replaces it, on first display and on each return to the slide.
  defp slide_hidden?(%{iframe: true, goto_position: goto} = assigns) when is_integer(goto) do
    assigns.state.position != goto or
      not is_nil(assigns.current_poll) or
      not is_nil(assigns.current_quiz) or
      not is_nil(assigns.current_word_cloud)
  end

  defp slide_hidden?(_assigns), do: false

  defp goto_position(value, event) when is_binary(value) and byte_size(value) <= 10 do
    with {position, ""} when position >= 0 and position <= 2_147_483_647 <- Integer.parse(value),
         true <-
           position < (event.presentation_file.length || 0) or
             not is_nil(Interactions.get_active_interaction(event, position)) do
      position
    else
      _ -> nil
    end
  end

  defp goto_position(_, _), do: nil

  # A join screen opened with `idle=1` parks the session after the last page,
  # on the first position that has no active interaction: attendees then see
  # neither a slide nor a question until the first activity is displayed.
  defp idle_position(event) do
    first = event.presentation_file.length || 0

    Enum.find(first..(first + 50), fn position ->
      is_nil(Interactions.get_active_interaction(event, position))
    end)
  end

  @impl true
  def handle_event(
        "goto",
        _params,
        %{assigns: %{goto_position: position, goto_used: false}} = socket
      )
      when is_integer(position) do
    {:noreply, apply_goto(socket, position)}
  end

  def handle_event(
        "goto_visible",
        _params,
        %{assigns: %{iframe: true, goto_position: position}} = socket
      )
      when is_integer(position) do
    {:noreply, apply_goto(socket, position)}
  end

  # A frame opened with `idle=1` parks the session shortly after it leaves the
  # screen, unless another frame was displayed in the meantime.
  def handle_event(
        "goto_hidden",
        _params,
        %{assigns: %{leave_idle: true, focus_token: token, event: event, state: state}} = socket
      )
      when not is_nil(token) do
    delay = Application.get_env(:claper, :frame_idle_delay, 3_000)
    FrameFocus.release(event.id, token, delay, park(event, state))

    {:noreply, socket}
  end

  def handle_event(event, _params, socket)
      when event in ["goto", "goto_visible", "goto_hidden"],
      do: {:noreply, socket}

  defp apply_goto(socket, position) do
    %{event: event, state: state} = socket.assigns
    socket = assign(socket, goto_used: true, initial_iframe_position: nil)

    if leader?(socket, event) do
      token = make_ref()
      FrameFocus.claim(event.id, token, focus_options(socket))
      socket = assign(socket, :focus_token, token)

      case Presentations.change_page(event, state, position) do
        {:ok, %{position: current}} when current == state.position -> socket
        {:ok, updated} -> assign_position(socket, updated)
        {:error, _} -> socket
      end
    else
      socket
    end
  end

  # A host can close an `idle=1` frame without notice when its slide is left:
  # the end of this process then parks the session, after a delay long enough
  # for a brief loss of connection to reconnect and claim the position again.
  defp focus_options(%{assigns: %{leave_idle: true, event: event, state: state}}) do
    delay = Application.get_env(:claper, :frame_idle_down_delay, 5_000)
    [owner: self(), on_down: {delay, park(event, state)}]
  end

  defp focus_options(_socket), do: []

  defp park(event, state) do
    fn -> Presentations.change_page(event, state, idle_position(event)) end
  end

  defp leader?(%{assigns: %{current_user: current_user}} = _socket, event) do
    Claper.Events.led_by?(current_user.email, event) || event.user.id == current_user.id
  end

  defp leader?(_socket, _event), do: false

  @impl true
  def handle_info(%{event: "presence_diff"}, %{assigns: %{event: event}} = socket) do
    attendees = Presence.list("event:#{event.uuid}")
    {:noreply, push_event(socket, "update-attendees", %{count: Enum.count(attendees)})}
  end

  @impl true
  def handle_info({:post_created, post}, socket) do
    {:noreply,
     socket
     |> update(:posts, fn posts -> posts ++ [post] end)}
  end

  @impl true
  def handle_info({:post_pinned, post}, socket) do
    {:noreply,
     socket
     |> update(:pinned_posts, fn pinned_posts -> pinned_posts ++ [post] end)}
  end

  @impl true
  def handle_info({:post_unpinned, post}, socket) do
    {:noreply,
     socket
     |> update(:pinned_posts, fn pinned_posts ->
       Enum.reject(pinned_posts, fn p -> p.id == post.id end)
     end)}
  end

  @impl true
  def handle_info({:state_updated, state}, socket) do
    if socket.assigns.state.position == state.position do
      {:noreply,
       socket
       |> assign(:state, state)
       |> push_event("page", %{current_page: state.position})
       |> push_event("reset-global-react", %{})
       |> poll_at_position()
       |> embed_at_position()
       |> word_cloud_at_position()}
    else
      {:noreply, assign_position(socket, state)}
    end
  end

  @impl true
  def handle_info({:post_updated, updated_post}, socket) do
    updated_posts = update_post_in_list(socket.assigns.posts, updated_post)
    updated_pinned_posts = update_post_in_list(socket.assigns.pinned_posts, updated_post)

    {:noreply,
     socket
     |> assign(:posts, updated_posts)
     |> assign(:pinned_posts, updated_pinned_posts)}
  end

  @impl true
  def handle_info({:post_deleted, post}, socket) do
    updated_posts = Enum.reject(socket.assigns.posts, fn p -> p.id == post.id end)
    updated_pinned_posts = Enum.reject(socket.assigns.pinned_posts, fn p -> p.id == post.id end)

    {:noreply,
     socket |> assign(:posts, updated_posts) |> assign(:pinned_posts, updated_pinned_posts)}
  end

  @impl true
  def handle_info({:poll_updated, poll}, socket) do
    if poll.enabled do
      {:noreply,
       socket
       |> update(:current_poll, fn _current_poll -> poll end)}
    else
      {:noreply,
       socket
       |> update(:current_poll, fn _current_poll -> nil end)}
    end
  end

  @impl true
  def handle_info({:poll_deleted, _poll}, socket) do
    {:noreply,
     socket
     |> update(:current_poll, fn _current_poll -> nil end)}
  end

  @impl true
  def handle_info({:form_updated, form}, socket) do
    if form.enabled do
      {:noreply,
       socket
       |> update(:current_form, fn _current_form -> form end)}
    else
      {:noreply,
       socket
       |> update(:current_form, fn _current_form -> nil end)}
    end
  end

  @impl true
  def handle_info({:form_deleted, _form}, socket) do
    {:noreply,
     socket
     |> update(:current_form, fn _current_form -> nil end)}
  end

  @impl true
  def handle_info({:embed_updated, embed}, socket) do
    if embed.enabled do
      {:noreply,
       socket
       |> update(:current_embed, fn _current_embed -> embed end)}
    else
      {:noreply,
       socket
       |> update(:current_embed, fn _current_embed -> nil end)}
    end
  end

  @impl true
  def handle_info({:embed_deleted, _embed}, socket) do
    {:noreply,
     socket
     |> update(:current_embed, fn _current_embed -> nil end)}
  end

  @impl true
  def handle_info({:quiz_updated, quiz}, socket) do
    {:noreply,
     socket
     |> update(:current_quiz, fn _current_quiz -> quiz end)}
  end

  @impl true
  def handle_info({:quiz_deleted, _quiz}, socket) do
    {:noreply,
     socket
     |> update(:current_quiz, fn _current_quiz -> nil end)}
  end

  # The message may be about another cloud, or carry a struct read before a word
  # was hidden, so the projected cloud is read again for the current slide.
  @impl true
  def handle_info({:word_cloud_updated, _word_cloud}, socket) do
    {:noreply, word_cloud_at_position(socket)}
  end

  @impl true
  def handle_info({:word_cloud_deleted, _word_cloud}, socket) do
    {:noreply, word_cloud_at_position(socket)}
  end

  @impl true
  def handle_info(
        {:word_cloud_entry_added, %WordCloud{id: id}},
        %{assigns: %{current_word_cloud: %WordCloud{id: id}}} = socket
      ) do
    {:noreply, word_cloud_at_position(socket)}
  end

  @impl true
  def handle_info({:chat_visible, value}, socket) do
    {:noreply,
     socket
     |> push_event("chat-visible", %{value: value})
     |> update(:chat_visible, fn _chat_visible -> value end)}
  end

  @impl true
  def handle_info({:show_only_pinned, value}, socket) do
    {:noreply,
     socket
     |> push_event("show_only_pinned", %{value: value})
     |> update(:show_only_pinned, fn _show_only_pinned -> value end)}
  end

  @impl true
  def handle_info({:poll_visible, value}, socket) do
    {:noreply,
     socket
     |> push_event("poll-visible", %{value: value})
     |> update(:poll_visible, fn _poll_visible -> value end)}
  end

  @impl true
  def handle_info({:join_screen_visible, value}, socket) do
    {:noreply,
     socket
     |> push_event("join-screen-visible", %{value: value})
     |> update(:join_screen_visible, fn _join_screen_visible -> value end)}
  end

  @impl true
  def handle_info({:react, type}, socket) do
    {:noreply,
     socket
     |> push_event("global-react", %{type: type})}
  end

  @impl true
  def handle_info(
        {:current_interaction, %Poll{} = interaction},
        socket
      ) do
    {:noreply,
     socket
     |> assign(:current_poll, interaction)
     |> assign(:current_embed, nil)
     |> assign(:current_form, nil)
     |> assign(:current_quiz, nil)
     |> assign(:current_word_cloud, nil)}
  end

  @impl true
  def handle_info(
        {:current_interaction, %Embed{} = interaction},
        socket
      ) do
    {:noreply,
     socket
     |> assign(:current_embed, interaction)
     |> assign(:current_poll, nil)
     |> assign(:current_form, nil)
     |> assign(:current_quiz, nil)
     |> assign(:current_word_cloud, nil)}
  end

  @impl true
  def handle_info(
        {:current_interaction, %Form{} = interaction},
        socket
      ) do
    {:noreply,
     socket
     |> assign(:current_form, interaction)
     |> assign(:current_poll, nil)
     |> assign(:current_embed, nil)
     |> assign(:current_quiz, nil)
     |> assign(:current_word_cloud, nil)}
  end

  @impl true
  def handle_info(
        {:current_interaction, %Quiz{} = interaction},
        socket
      ) do
    {:noreply,
     socket
     |> assign(:current_quiz, interaction)
     |> assign(:current_poll, nil)
     |> assign(:current_embed, nil)
     |> assign(:current_form, nil)
     |> assign(:current_word_cloud, nil)}
  end

  @impl true
  def handle_info(
        {:current_interaction, %WordCloud{}},
        socket
      ) do
    {:noreply,
     socket
     |> word_cloud_at_position()
     |> assign(:current_poll, nil)
     |> assign(:current_embed, nil)
     |> assign(:current_form, nil)
     |> assign(:current_quiz, nil)}
  end

  @impl true
  def handle_info(
        {:current_interaction, nil},
        socket
      ) do
    {:noreply,
     socket
     |> assign(:current_poll, nil)
     |> assign(:current_embed, nil)
     |> assign(:current_form, nil)
     |> assign(:current_quiz, nil)
     |> assign(:current_word_cloud, nil)}
  end

  @impl true
  def handle_info(
        {:review_quiz_questions},
        socket
      ) do
    send_update(
      ClaperWeb.EventLive.ManageableQuizComponent,
      id: "#{socket.assigns.current_quiz.id}-quiz",
      current_question_idx: 0
    )

    {:noreply, socket |> assign(:current_question_idx, 0)}
  end

  @impl true
  def handle_info(
        {:next_quiz_question},
        socket
      ) do
    idx =
      if socket.assigns.current_question_idx <
           length(socket.assigns.current_quiz.quiz_questions) - 1,
         do: socket.assigns.current_question_idx + 1,
         else: -1

    send_update(
      ClaperWeb.EventLive.ManageableQuizComponent,
      id: "#{socket.assigns.current_quiz.id}-quiz",
      current_question_idx: idx
    )

    {:noreply, socket |> assign(:current_question_idx, idx)}
  end

  @impl true
  def handle_info(
        {:prev_quiz_question},
        socket
      ) do
    idx =
      if socket.assigns.current_question_idx > 0,
        do: socket.assigns.current_question_idx - 1,
        else: 0

    send_update(
      ClaperWeb.EventLive.ManageableQuizComponent,
      id: "#{socket.assigns.current_quiz.id}-quiz",
      current_question_idx: idx
    )

    {:noreply, socket |> assign(:current_question_idx, idx)}
  end

  @impl true
  def handle_info({:transcription_created, transcription}, socket) do
    {:noreply, socket |> assign(:transcription_text, transcription.text)}
  end

  @impl true
  def handle_info({:transcription_delta, text}, socket) do
    {:noreply, socket |> assign(:transcription_text, text)}
  end

  @impl true
  def handle_info({:transcription_config_updated, config}, socket) do
    {:noreply, socket |> assign(:transcription_config, config)}
  end

  @impl true
  def handle_info({:transcription_config_deleted, _config}, socket) do
    {:noreply, socket |> assign(:transcription_config, nil)}
  end

  @impl true
  def handle_info(_, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :show, _params) do
    socket
  end

  defp assign_position(socket, state) do
    socket
    |> assign(:state, state)
    |> push_event("page", %{current_page: state.position})
    |> push_event("reset-global-react", %{})
    |> poll_at_position()
    |> form_at_position()
    |> embed_at_position()
    |> quiz_at_position()
    |> word_cloud_at_position()
  end

  defp poll_at_position(%{assigns: %{event: event, state: state}} = socket) do
    with poll <-
           Claper.Polls.get_poll_current_position(
             event.presentation_file.id,
             state.position
           ) do
      socket |> assign(:current_poll, poll)
    end
  end

  defp form_at_position(%{assigns: %{event: event, state: state}} = socket) do
    with form <-
           Claper.Forms.get_form_current_position(
             event.presentation_file.id,
             state.position
           ) do
      socket |> assign(:current_form, form)
    end
  end

  defp embed_at_position(%{assigns: %{event: event, state: state}} = socket) do
    with embed <-
           Claper.Embeds.get_embed_current_position(
             event.presentation_file.id,
             state.position
           ) do
      socket |> assign(:current_embed, embed)
    end
  end

  defp quiz_at_position(%{assigns: %{event: event, state: state}} = socket) do
    with quiz <-
           Claper.Quizzes.get_quiz_current_position(
             event.presentation_file.id,
             state.position
           ) do
      socket |> assign(:current_quiz, quiz) |> assign(:current_question_idx, 0)
    end
  end

  defp word_cloud_at_position(%{assigns: %{event: event, state: state}} = socket) do
    word_cloud =
      Claper.WordClouds.get_word_cloud_current_position(
        event.presentation_file.id,
        state.position
      )

    assign_word_cloud(socket, word_cloud)
  end

  defp assign_word_cloud(socket, %WordCloud{} = word_cloud) do
    socket
    |> assign(:current_word_cloud, word_cloud)
    |> assign(:word_cloud_words, Claper.WordClouds.list_words(word_cloud))
  end

  defp assign_word_cloud(socket, nil) do
    socket
    |> assign(:current_word_cloud, nil)
    |> assign(:word_cloud_words, [])
  end

  defp list_posts(_socket, event_id) do
    Claper.Posts.list_posts(event_id, [:event, :reactions])
  end

  defp list_pinned_posts(_socket, event_id) do
    Claper.Posts.list_pinned_posts(event_id, [:event, :reactions])
  end
end
