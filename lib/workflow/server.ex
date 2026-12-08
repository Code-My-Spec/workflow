defmodule Workflow.Server do
  @moduledoc """
  The loop's line to the server: it dials out (a server cannot reach into a
  developer's machine), joins the channel `loop:<project_id>`, and relays text
  between the server's chat agent and the manager. The server pushes `"say"`
  (`ref`, `text`); the manager is told the text exactly as `POST /manager` tells
  it (`Workflow.Manager.tell/1`) and `"said"` (the same `ref`, the reply `text`)
  goes back. The loop also pushes `"report"`, a work's whole picture
  (`Workflow.Report`), and reads nothing back for it.

  The server pushes `"event"` (`work`, `name`, `payload`): it is recorded for
  that work (`Workflow.Run.event/3`), as `POST /works/:id/events` records one.
  The loop pushes `"presign"` and `"uploaded"` for evidence (`Workflow.Upload`)
  and `"pushed"` (`branch`, `commit`, the landing `work`) once it has pushed the main copy, and
  `"message"` (`text`) for the person's chat inbox, answered ok `id`
  (the manager's `message_chat`).

  A work is a server record (`Workflow.Works`, `notes/works_contract.md`): the
  loop calls `"hand_in"` and `"claim"`, the server pushes `"work"` for a record
  it made, and at its first join the loop calls `"claimed"` to run its works on.

  The join carries `harness_id` when `CMS_HARNESS_ID` is set, and `"messages"`
  true: the loop takes the server's message store. The server pushes
  `"message"` (`id`, `thread`, `from`, `from_project`, `from_project_name`,
  `to`, `text`, `reply_to`, `sent_at`), handled and acknowledged by
  `Workflow.Messages.received/1`; the loop sends with the call `"send"`
  (`Workflow.Messages.send/4`). An older server's `"wake"` (`text`) is told the
  manager as a say is.

  Started only when `config.json` has a `"server"` object:
  `{"url": "wss://host/socket/websocket", "project_id": "..."}`, and optionally
  `"state_dir"` (default `$CMS_STATE_DIR`, else `~/.codemyspec`). Each entry of
  `"servers"`, a list of the same objects, gets a line of its own that is sent
  every report and `"pushed"` (`lines/0`, `push_all/2`) and answers its own
  says and events; calls, uploads and the chat inbox stay on `"server"`'s. The credential
  is the loop's own device sign-in (`workflow sign-in`, see `Workflow.SignIn`),
  re-read at every reconnect and refreshed before dialing when about to expire.
  """
  use Slipstream

  require Logger
  require Workflow.Project

  @doc "The `{event, payload}` pushed back for a `\"say\"`, running the manager as the route does."
  @spec answer(map(), (String.t() -> String.t() | nil)) :: {String.t(), map()}
  def answer(%{"ref" => ref, "text" => text}, tell \\ &Workflow.Manager.tell/1) do
    reply =
      try do
        if Workflow.Manager.configured(),
          do: tell.(text) || "",
          else: "The loop has no manager configured, so nothing was said to it."
      catch
        kind, why -> "The manager failed (#{kind}): #{Exception.format_banner(kind, why)}"
      end

    {"said", %{"ref" => ref, "text" => reply}}
  end

  @doc """
  Pushes `event` and waits for the server's reply: `{:ok, payload}`, or
  `{:error, why}` with no line, no reply in `timeout`, or a refusal.
  """
  @spec call(String.t(), map(), timeout()) :: {:ok, map()} | {:error, term()}
  def call(event, payload, timeout \\ 15_000)

  # The loop's pulls as switched in memory (`Workflow.Run.pulls/0`): refused
  # here when off, so a work ending in code loaded before the switch pulls
  # nothing either, and sent within the project's caps when it has some.
  def call("pull", payload, timeout) do
    case Workflow.Run.pulls() do
      :off ->
        skipped(
          if Application.get_env(:workflow, :pulls_off, false),
            do: "every project's pulls are switched off",
            else: "this project is not in the pull list"
        )

      :open ->
        asking()
        pushed("pull", payload, timeout)

      %{} = caps ->
        offered = payload["free"] || %{}
        free = Workflow.Run.capped(offered, caps)

        if Enum.all?(free, fn {_worker, n} -> n == 0 end) do
          skipped(
            "nothing is free within its caps: free #{inspect(offered)}, caps #{inspect(caps)}, " <>
              "#{Workflow.Run.running()} of its works running"
          )
        else
          asking()
          pushed("pull", Map.put(payload, "free", free), timeout)
        end
    end
  end

  def call(event, payload, timeout), do: pushed(event, payload, timeout)

  # Seen in the auction drill (2026-12-07): a project left out of the pull list
  # pulled nothing and said nothing. Why a pull is not sent is logged, once each
  # time the reason changes, not at every tick.
  defp skipped(why) do
    key = {__MODULE__, :pull_skipped, Workflow.Project.current()}

    if :persistent_term.get(key, nil) != why do
      :persistent_term.put(key, why)
      Logger.info("[Workflow] not pulling: #{why}")
    end

    {:error, :pulls_off}
  end

  defp asking do
    key = {__MODULE__, :pull_skipped, Workflow.Project.current()}
    if :persistent_term.get(key, nil), do: :persistent_term.erase(key)
    :ok
  end

  defp pushed(event, payload, timeout) do
    case line() do
      nil -> {:error, :no_server}
      pid -> GenServer.call(pid, {:push, event, payload}, timeout)
    end
  catch
    :exit, why -> {:error, {:no_reply, why}}
  end

  @doc "Pushes `event` with nothing waited for; nothing with no line."
  @spec push(String.t(), map()) :: :ok
  def push(event, payload) do
    with pid when is_pid(pid) <- line(),
         do: send(pid, {:push, event, payload})

    :ok
  end

  @doc "Pushes `event` on every line (`lines/0`), nothing waited for."
  @spec push_all(String.t(), map()) :: :ok
  def push_all(event, payload) do
    for pid <- lines(), do: send(pid, {:push, event, payload})
    :ok
  end

  @doc "Every line that is up: `\"server\"`'s, then one per `\"servers\"` entry."
  @spec lines() :: [pid()]
  def lines do
    extra = Workflow.Project.get(:servers) || []
    names = [__MODULE__ | Enum.map(1..length(extra)//1, &name/1)]
    for name <- names, pid = GenServer.whereis(Workflow.Project.via(name)), do: pid
  end

  # The line to `"server"`, of the calling process's project.
  defp line, do: GenServer.whereis(Workflow.Project.via(__MODULE__))

  @doc "The name of the `n`th extra line."
  def name(n), do: Module.concat(__MODULE__, "Line#{n}")

  # Named, so `Workflow.Report` finds the lines to send a report on.
  def start_link(%{} = server), do: start_link({server, __MODULE__, nil})

  def start_link({%{} = server, name, project}),
    do: Slipstream.start_link(__MODULE__, {server, project}, name: name)

  @impl Slipstream
  def init({server, project}) do
    Workflow.Project.enter(project)

    socket =
      new_socket() |> assign(:server, server) |> assign(:topic, "loop:#{server["project_id"]}")

    {:ok, connect!(socket, dial(server))}
  end

  @impl Slipstream
  def handle_connect(socket), do: {:ok, join(socket, socket.assigns.topic, joining())}

  # The harness this loop runs on, as `CMS_HARNESS_ID` names it (none when
  # unset), and that it takes the server's messages.
  defp joining do
    case System.get_env("CMS_HARNESS_ID") do
      "" <> id when id != "" -> %{"harness_id" => id, "messages" => true}
      _none -> %{"messages" => true}
    end
  end

  @impl Slipstream
  def handle_message(_topic, "say", %{"ref" => _, "text" => "" <> _} = say, socket) do
    me = self()
    Logger.info("[Workflow.Server] say #{say["ref"]}")
    Workflow.Project.task(fn -> send(me, {:said, answer(say)}) end)
    {:ok, socket}
  end

  def handle_message(_topic, "event", %{"work" => "" <> id, "name" => "" <> name} = event, socket) do
    Logger.info("[Workflow.Server] event #{name} for #{id}")
    Workflow.Project.task(fn -> Workflow.Run.event(id, name, event["payload"]) end)
    {:ok, socket}
  end

  # Seen live: the server sends a round's answers flat, named by "event" not
  # "name" (`{"event": "answers", "work", "round", "answers"}`), and the clause
  # above dropped them, so an answered interview sat waiting.
  def handle_message(topic, "event", %{"work" => _, "event" => "" <> name} = event, socket),
    do:
      handle_message(
        topic,
        "event",
        %{"work" => event["work"], "name" => name, "payload" => event},
        socket
      )

  # A work the server made at hand-in: claimed, then run (`Workflow.Works`).
  def handle_message(_topic, "work", %{"id" => "" <> id, "kind" => "" <> _} = record, socket) do
    Logger.info("[Workflow.Server] work #{id}")
    Workflow.Project.task(fn -> Workflow.Works.taken(record) end)
    {:ok, socket}
  end

  # A work the server starts outside the queue (a triage): run directly.
  def handle_message(_topic, "run", %{"id" => "" <> id, "kind" => "" <> _} = record, socket) do
    Logger.info("[Workflow.Server] run #{id}")
    Workflow.Project.task(fn -> Workflow.Works.direct(record) end)
    {:ok, socket}
  end

  # One from the server's message store; its handling may run an agent's turn.
  def handle_message(_topic, "message", %{"id" => id} = message, socket) do
    Logger.info("[Workflow.Server] message #{id} to #{message["to"]}")
    Workflow.Project.task(fn -> Workflow.Messages.received(message) end)
    {:ok, socket}
  end

  # Support's answer from an older server, told the manager as a say is.
  def handle_message(_topic, "wake", %{"text" => "" <> text} = wake, socket) do
    Logger.info("[Workflow.Server] wake from #{wake["from"]} on #{wake["thread_id"]}")
    Workflow.Project.task(fn -> answer(%{"ref" => wake["thread_id"], "text" => text}) end)
    {:ok, socket}
  end

  # A server's "resume" push is nothing: the loop runs an answered work on by
  # itself (`Workflow.Run.event/3`).
  def handle_message(_topic, "resume", _payload, socket), do: {:ok, socket}

  def handle_message(_topic, _event, _payload, socket), do: {:ok, socket}

  # A push whose reply is waited on: the caller is answered when it comes.
  @impl Slipstream
  def handle_call({:push, event, payload}, from, socket) do
    case push(socket, socket.assigns.topic, event, payload) do
      {:ok, ref} ->
        calls = Map.put(socket.assigns[:calls] || %{}, ref, from)
        {:noreply, assign(socket, calls: calls, last_push: event)}

      {:error, why} ->
        {:reply, {:error, why}, socket}
    end
  end

  @impl Slipstream
  def handle_reply(ref, reply, socket) do
    case Map.pop(socket.assigns[:calls] || %{}, ref) do
      {nil, _calls} ->
        {:ok, socket}

      {from, calls} ->
        GenServer.reply(from, reply)
        {:ok, assign(socket, :calls, calls)}
    end
  end

  @impl Slipstream
  def handle_info({:said, {event, payload}}, socket) do
    Logger.info("[Workflow.Server] said #{payload["ref"]}")
    push(socket, socket.assigns.topic, event, payload)
    {:noreply, assign(socket, :last_push, event)}
  end

  def handle_info({:push, event, payload}, socket) do
    case push(socket, socket.assigns.topic, event, payload) do
      {:ok, _ref} ->
        {:noreply, assign(socket, :last_push, event)}

      {:error, why} ->
        Logger.warning("[Workflow.Server] #{event} not sent to #{host(socket)}: #{inspect(why)}")
        {:noreply, socket}
    end
  end

  # A work's whole picture (`Workflow.Report`). A send that fails is logged and
  # kept, the newest a work, in the order the works last changed, and sent at
  # the next join (`handle_join/3`). Seen live: a picture dropped while the line
  # was down left the server showing a work at a step it had left.
  # A server that does not take reports (see `handle_topic_close/3`) is sent none.
  def handle_info({:report, _report}, %{assigns: %{no_reports: true}} = socket),
    do: {:noreply, socket}

  def handle_info({:report, report}, socket) do
    # Each line's server knows the project by its own id.
    report =
      case socket.assigns[:server] do
        %{"project_id" => "" <> id} when is_map_key(report, "project") ->
          %{report | "project" => id}

        _none ->
          report
      end

    case push(socket, socket.assigns.topic, "report", report) do
      {:ok, _ref} ->
        {:noreply, assign(socket, :last_push, "report")}

      {:error, why} ->
        Logger.warning(
          "[Workflow.Server] report on #{report["work"]} not sent to #{host(socket)}: #{inspect(why)}"
        )

        {:noreply, kept(socket, report)}
    end
  end

  defp kept(socket, %{"status" => _, "work" => work} = report) do
    kept = Enum.reject(socket.assigns[:kept] || [], &(&1["work"] == work))
    assign(socket, :kept, kept ++ [report])
  end

  defp kept(socket, _report), do: socket

  # A refused or dropped join is tried again after Slipstream's `rejoin_after_msec`
  # pause. Slipstream sets its rejoin count back to 0 on every join that succeeds,
  # so a channel that is joined and then closes would be rejoined at its first
  # pause every time: the count of closes is kept here and given back to it, so
  # the pause grows on each close up to the list's last (its cap).
  #
  # A channel that crashes straight after a report is taken as a server that does
  # not take reports (an older app): no more are pushed for the life of the process.
  @impl Slipstream
  def handle_topic_close(topic, reason, socket) do
    Logger.warning("[Workflow.Server] #{topic} closed: #{inspect(reason)}")
    closes = Map.get(socket.assigns, :closes, 0)

    socket =
      socket
      |> no_reports(reason)
      |> assign(closes: closes + 1, last_push: nil)

    socket =
      if Map.has_key?(socket.joins, topic),
        do: put_in(socket.joins[topic].rejoin_counter, closes),
        else: socket

    rejoin(socket, topic)
  end

  defp no_reports(%{assigns: %{last_push: "report"} = assigns} = socket, reason)
       when not is_map_key(assigns, :no_reports) do
    case reason do
      {:error, %{"reason" => "channel_crash"}} ->
        Logger.warning(
          "[Workflow.Server] the channel crashed on a report: this server does not take reports, so no more are sent"
        )

        assign(socket, :no_reports, true)

      _other ->
        socket
    end
  end

  defp no_reports(socket, _reason), do: socket

  @impl Slipstream
  def handle_join(topic, reply, socket) do
    Logger.info("[Workflow.Server] joined #{topic} on #{host(socket)}")

    # The project's plugins, by name, where `"server"`'s join reply carries them
    # (`Workflow.Plugin.tell/1`). A server that sends none leaves the config file's.
    with %{"plugins" => [_ | _] = names} <- reply,
         true <- line() == self(),
         {:error, why} <- Workflow.Plugin.tell(names) do
      Logger.error("[Workflow.Server] #{topic}: #{why}; the config file's plugins stay in use")
    end

    # Each join, first or again, sends once each report kept while the line was
    # down, then reports every work in flight as it is now, so a work's newest
    # picture is its last; the first join also every journey file with no work,
    # as not started.
    started = if socket.assigns[:started], do: [], else: Workflow.Report.unstarted(repo())
    kept = socket.assigns[:kept] || []

    for report <- kept ++ Workflow.Report.in_flight() ++ started,
        do: send(self(), {:report, report})

    # The first join of `"server"`'s line after the loop starts: the works it has
    # claimed are read back from their records and run on (`Workflow.Works.recover/0`).
    if line() == self() and !socket.assigns[:started],
      do: Workflow.Project.task(fn -> Workflow.Works.recover() end)

    # A line that only reports (`"servers"`) asks for no claimed works, so its
    # server never learned which of them the loop still holds: each join tells
    # it, as `state`, and it stops the rest. Seen live (issue 845b98ef): a local
    # server kept a work running, and alerting, a week after the loop stopped
    # it. `"server"`'s own line is told by `Workflow.Works.recover/0`.
    if line() != self(),
      do: send(self(), {:push, "state", %{"works" => Workflow.Run.held_names()}})

    {:ok, assign(socket, started: true, kept: [])}
  end

  # The repository works are cut from, the manager's.
  defp repo do
    case Workflow.Manager.configured() do
      %{"repo" => "" <> repo} -> repo
      _none -> nil
    end
  end

  # Each retry dials with the credential as it is now, refreshed if expiring, in
  # the `x-cms-token` header. A header connect refused with 403 (a server not yet
  # taking the header) is tried once with the token in the query form; no other
  # failure is, and the next retry after that is the header again.
  @impl Slipstream
  def handle_disconnect(reason, socket) do
    # Seen live: the line dropped every couple of minutes with nothing to say why.
    if line() == self(),
      do: Logger.warning("[Workflow.Server] disconnected: #{inspect(reason, limit: 20)}")

    form = if refused?(reason) and socket.assigns[:form] != :query, do: :query, else: :header
    dial = dial(socket.assigns.server, form)
    config = %{socket.channel_config | uri: URI.parse(dial[:uri]), headers: dial[:headers]}
    reconnect(%{assign(socket, :form, form) | channel_config: config})
  end

  # Which line a log line is about: four lines logged alike read as one dropping.
  defp host(%{assigns: %{server: %{"url" => url}}}), do: URI.parse(url).host
  defp host(_socket), do: "?"

  defp refused?({:error, {:upgrade_failure, %{status_code: 403}}}), do: true
  defp refused?(_reason), do: false

  @doc """
  What to dial: the server's url, and a token from `Workflow.SignIn.token/2`
  (refreshed if expiring) in the `x-cms-token` header, or with `form` `:query`
  in the url's query string instead (for a server not yet taking the header).
  """
  @spec dial(map(), :header | :query, Workflow.SignIn.http()) :: keyword()
  def dial(%{"url" => url} = server, form \\ :header, http \\ &Workflow.SignIn.post/2) do
    case {Workflow.SignIn.token(server, http), form} do
      {nil, _form} ->
        Logger.warning(
          "[Workflow.Server] no sign-in for #{Workflow.SignIn.base(url)}; run `workflow sign-in`"
        )

        [uri: url, headers: []]

      {token, :header} ->
        [uri: url, headers: [{"x-cms-token", token}]]

      {token, :query} ->
        query =
          if(String.contains?(url, "?"), do: "&", else: "?") <> URI.encode_query(token: token)

        [uri: url <> query, headers: []]
    end
  end
end
