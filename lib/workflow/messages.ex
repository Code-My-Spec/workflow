defmodule Workflow.Messages do
  @moduledoc """
  Messages between named recipients: kept first, then delivered.

  A message is to, from and text. Keeping it appends it, as one JSON line, to
  the recipient's inbox: `inbox/<to>.jsonl` beside the works directory.

  Delivery depends only on the recipient's kind, named under `:recipients` in
  the configuration, `%{"name" => %{"kind" => kind, ...}}`:

    * `"service"`, one the service runs itself (the project manager, which is
      also what `"manager"` is when no recipient of that name is configured
      and the manager has an `"agent"`): it gets the message as its next turn
      and its answer comes back. A manager with no `"agent"` and no recipient
      of that name is an inbox, as `"chat"` is.
    * `"claude-code"`, with a `"socket"`: the message is dropped into the
      session socket as one user message.
    * `"codex"`, with a `"thread"`: the message is queued with
      `codex queue --thread <thread> --message <text>`.
    * `"chat"`, or a name not configured: nothing is pushed; it sits in the inbox.

  What a service-run recipient answers to a message from `"workflow"` (the
  loop) is logged as one warning naming the work and kept in the chat's inbox,
  where the owner's chat reads it.

  A failed delivery leaves the message in the inbox and is reported in the
  answer; it is never raised.

  The socket connect (`:connect`) and the command (`:cmd`) are the
  application's to replace, so tests touch no real socket and no real codex.

  The server also keeps a message store of its own, between projects' parties.
  An address there is "manager", "product_manager", "chat" or "work:<id>" of the
  sender's own project, "support" for Code My Spec support, and, from support,
  "project:<id>/manager" or "project:<id>/chat". `send/4` sends one; the server
  pushes each one to this loop as `"message"`, handled by `received/1`: to
  support, to the manager, or to a work, each with the server's stamp of who
  sent it on a line of its own above the text; one to the product manager is
  handed in as an `interview` work `ask-<id>`, since it acts only in a work.
  """

  require Logger

  @ask "This is not from a person. It is a message to you, the product manager, from the " <>
         "party its first line names: an ask to correct or change story or journey files, " <>
         "or to remove or change an entry of the project's queue (`list_queue`, " <>
         "`delete_queue_entry`, `update_queue_entry`), which changes no file. " <>
         "Do what it asks if it is yours to do, commit, and call `decide` with pass. Ask the " <>
         "person only when doing it would change what the product does and the message does " <>
         "not settle how; otherwise open no round. If it is not yours to do, change nothing, " <>
         "commit nothing, and call `decide` with pass, saying why in its note: a pass with " <>
         "nothing committed ends this work. Never fail it for that."

  @connect_timeout_ms 2_000

  @doc """
  Keeps `text` from `from` in `to`'s inbox, then delivers it. `{:ok, answer}`,
  or `{:error, why}` when delivery failed (the message is still kept).
  """
  @spec say(String.t(), String.t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def say(to, from, text) do
    keep(%{to: to, from: from, text: text})
    recipient = recipient(to)
    text = if from == "workflow", do: trimmed(text), else: text

    try do
      recipient |> deliver_to(to, text) |> answered(recipient, to, from, text)
    rescue
      error -> {:error, "Kept in #{to}'s inbox, but delivery failed: #{Exception.message(error)}"}
    catch
      kind, reason ->
        {:error, "Kept in #{to}'s inbox, but delivery failed: #{inspect({kind, reason})}"}
    end
  end

  @doc """
  Sends `text` through the server's message store, from `from` to the address
  `to`, answering the message `reply_to` when given: `{:ok, %{"id", "thread"}}`,
  or `{:error, why}`, with `%{"reason" => words}` when the server refused it.
  """
  @spec send(String.t(), String.t(), String.t(), String.t() | nil) ::
          {:ok, map()} | {:error, term()}
  def send(to, from, text, reply_to \\ nil) do
    message = %{"to" => to, "from" => from, "text" => text}
    message = if reply_to, do: Map.put(message, "reply_to", reply_to), else: message
    Workflow.Server.call("send", message)
  end

  @doc "`send/4`, answered in words, for an agent's tool."
  @spec sent(term(), String.t(), term(), String.t() | nil) :: String.t()
  def sent("" <> to, from, "" <> text, reply_to) when to != "" and text != "" do
    case send(to, from, text, reply_to) do
      {:ok, %{"id" => id} = sent} ->
        "Sent to #{to}, as message #{id} on thread #{sent["thread"]}."

      {:error, :no_server} ->
        "Not sent: there is no server configured, so nothing was sent."

      {:error, %{"reason" => why}} ->
        "Not sent: the server refused it: #{why}"

      other ->
        "Not sent: #{inspect(other)}"
    end
  end

  def sent(_to, _from, _text, _reply_to), do: "Not sent: it needs both `to` and `text`."

  @doc """
  Handles one message the server pushed, by its `"to"`, then acknowledges it
  with `"read"`. The server pushes again, at the next join, any it was not told
  was read, so one already handled is acknowledged and not acted on again.
  """
  @spec received(map()) :: :ok
  def received(%{"id" => id} = message) do
    id = to_string(id)

    # A repeat pushed while the first is still being handled waits for it.
    :global.trans({{__MODULE__, handled_path(), id}, self()}, fn ->
      if id not in handled() do
        route(message)
        File.mkdir_p!(Path.dirname(handled_path()))
        File.write!(handled_path(), id <> "\n", [:append])
      end

      acknowledge(id)
    end)
  end

  defp route(%{"to" => "support"} = message), do: Workflow.Support.answer(message)

  defp route(%{"to" => "manager"} = message) do
    if Workflow.Manager.tell(stamped(message)) == nil,
      do: Logger.warning("[Workflow.Messages] #{message["id"]}: no manager to tell")
  end

  # Seen live (2026-12-06): nine asks from a project's manager to its product
  # manager were logged as taken by nobody and dropped, and a build waited on
  # them for an hour. The product manager acts only in a work, so an ask is
  # handed in as one. The server's address is "product_manager"; the manager's
  # tool said "product", which the server refuses, so both are taken here.
  defp route(%{"to" => to, "id" => id} = message) when to in ~w(product product_manager) do
    work = %{
      "kind" => "interview",
      "id" => "ask-" <> String.slice(to_string(id), 0, 8),
      "text" => @ask <> "\n\n" <> stamped(message)
    }

    case Workflow.Works.hand_in(work) do
      {:error, why} ->
        Logger.warning(
          "[Workflow.Messages] #{id}: not handed to the product manager: #{inspect(why)}"
        )

      _handed ->
        :ok
    end
  end

  defp route(%{"to" => "work:" <> id} = message) do
    repo = (Workflow.Manager.configured() || %{})["repo"]

    with nil <- Workflow.Checkout.refused(id),
         true <- is_binary(repo),
         :ok <- Workflow.Checkout.say_to(Workflow.Checkout.root(repo, id), id, stamped(message)) do
      :ok
    else
      _none -> Logger.warning("[Workflow.Messages] #{message["id"]}: no work #{id} to tell")
    end
  end

  defp route(message),
    do:
      Logger.warning(
        "[Workflow.Messages] #{message["id"]}: nobody here takes #{inspect(message["to"])}"
      )

  @doc """
  A message as its receiver sees it: the server's stamp (id, sender, project,
  thread) on a line of its own, then the text. Only the stamp says who sent it.
  """
  @spec stamped(map()) :: String.t()
  def stamped(%{"id" => id} = message) do
    "[Message #{id} from #{message["from"]} of #{message["from_project_name"]}, thread " <>
      "#{message["thread"]}; reply with send_message reply_to #{id}]\n\n#{message["text"]}"
  end

  defp acknowledge(id) do
    with {:error, why} <- Workflow.Server.call("read", %{"id" => id}),
         do: Logger.warning("[Workflow.Messages] #{id} not acknowledged: #{inspect(why)}")

    :ok
  end

  # The ids of the server's messages already handled, beside the works directory.
  defp handled_path,
    do: Path.join(Path.dirname(Workflow.Run.works_dir()), "messages-handled")

  defp handled do
    case File.read(handled_path()) do
      {:ok, body} -> String.split(body, "\n", trim: true)
      {:error, _none} -> []
    end
  end

  @doc "The messages kept for `name` since it last asked; they are marked read."
  @spec unread(String.t()) :: [map()]
  def unread(name) do
    path = inbox(name)

    case File.read(path) do
      {:ok, body} ->
        lines = unread_lines(path, body)
        File.write!(path <> ".read", Integer.to_string(byte_size(body)))
        Enum.map(lines, &Jason.decode!/1)

      {:error, _none} ->
        []
    end
  end

  @doc "How many messages are kept for `name` since it last asked; none are marked read."
  @spec waiting(String.t()) :: non_neg_integer()
  def waiting(name) do
    path = inbox(name)

    case File.read(path) do
      {:ok, body} -> length(unread_lines(path, body))
      {:error, _none} -> 0
    end
  end

  # The lines of `body`, the inbox at `path`, past its read mark.
  defp unread_lines(path, body) do
    from =
      case File.read(path <> ".read") do
        {:ok, at} -> min(String.to_integer(String.trim(at)), byte_size(body))
        {:error, _none} -> 0
      end

    body
    |> binary_part(from, byte_size(body) - from)
    |> String.split("\n", trim: true)
  end

  @doc "Where `name`'s messages are kept."
  @spec inbox(String.t()) :: String.t()
  def inbox(name),
    do: Path.join([Path.dirname(Workflow.Run.works_dir()), "inbox", "#{name}.jsonl"])

  @notice_head 1_500
  @notice_tail 2_500

  # A loop notice can carry a recipe's whole output: one was 112 KB, ~50k
  # tokens, kept in the manager's history from then on. Its head says what
  # stopped, its tail says why and what to do; the inbox keeps all of it.
  @doc false
  def trimmed(text) do
    length = String.length(text)

    if length <= @notice_head + @notice_tail do
      text
    else
      String.slice(text, 0, @notice_head) <>
        "\n[#{length - @notice_head - @notice_tail} characters cut]\n" <>
        String.slice(text, -@notice_tail, @notice_tail)
    end
  end

  defp keep(%{to: to} = message) do
    path = inbox(to)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Jason.encode!(message) <> "\n", [:append])
  end

  # A service-run recipient's answer to the loop has nobody on the other end of
  # the call: it is logged, naming the work, and kept for the owner's chat.
  defp answered({:ok, "" <> answer} = said, %{"kind" => "service"}, to, "workflow", text)
       when answer != "" do
    work = text |> String.split(":", parts: 2) |> hd()
    Logger.warning("#{work}: #{to} answered the loop: #{answer}")
    keep(%{to: "chat", from: to, text: answer})
    said
  end

  defp answered(said, _recipient, _to, _from, _text), do: said

  defp recipient(name) do
    case Workflow.Project.get(:recipients, %{}) do
      %{^name => %{} = recipient} -> recipient
      _none when name == "manager" -> manager_recipient(Workflow.Manager.configured())
      _none -> %{"kind" => "chat"}
    end
  end

  # The service runs the manager's turns only where it has an agent to run on;
  # a manager with none is an inbox, its messages read by whoever acts for it.
  defp manager_recipient(%{"agent" => %{}}), do: %{"kind" => "service"}
  defp manager_recipient(%{}), do: %{"kind" => "chat"}
  defp manager_recipient(_none), do: %{"kind" => "service"}

  defp deliver_to(%{"kind" => "service"}, _to, text) do
    case Workflow.Manager.configured() do
      nil -> {:error, "no manager is configured"}
      _manager -> {:ok, Workflow.Manager.tell(text)}
    end
  end

  defp deliver_to(%{"kind" => "claude-code", "socket" => socket}, to, text),
    do: delivered(to, deliver(socket, text))

  defp deliver_to(%{"kind" => "codex", "thread" => thread}, to, text),
    do: delivered(to, queue_into(thread, text))

  defp deliver_to(%{"kind" => "chat"}, to, _text),
    do: {:ok, "Kept in #{to}'s inbox; nothing is pushed to #{to}."}

  defp deliver_to(recipient, to, _text),
    do:
      {:error,
       "Kept in #{to}'s inbox, but #{inspect(recipient)} is not a recipient to deliver to."}

  defp delivered(to, :ok),
    do: {:ok, "Delivered to #{to}. It does not answer here: the reply will be in the inbox."}

  defp delivered(to, {:error, reason}),
    do: {:error, "Kept in #{to}'s inbox, but delivery failed: #{inspect(reason)}"}

  # Ported from CmsHarness.Agents.Terminal.queue_into/2.
  defp queue_into(thread, text) do
    codex = Application.get_env(:workflow, :codex_command, "codex")

    case cmd(codex, ["queue", "--thread", thread, "--message", text]) do
      {_out, 0} -> :ok
      {out, status} -> {:error, {:codex_queue, status, String.trim(out)}}
    end
  end

  defp cmd(command, args),
    do:
      Application.get_env(:workflow, :cmd, &System.cmd/3).(command, args, stderr_to_stdout: true)

  # Ported from CmsHarness.Agents.Terminal.deliver/2: `text` as one user message.
  defp deliver(socket, text) do
    frames = auth_frame(socket) ++ [frame(text)]

    with {:ok, conn} <- connect(socket) do
      result = :gen_tcp.send(conn, frames)
      :gen_tcp.close(conn)
      result
    end
  end

  defp frame(text),
    do: Jason.encode!(%{type: "user", message: %{role: "user", content: text}}) <> "\n"

  # Sent whenever the session published a key, as peers of the same user do.
  defp auth_frame(socket) do
    case peer_token(socket) do
      nil -> []
      token -> [Jason.encode!(%{type: "auth", token: token}) <> "\n"]
    end
  end

  # The peer token the session at `socket` published, or nil: a session writes
  # `<pid>.<sha256 of its socket path>.key` into its config directory's `sessions/`.
  defp peer_token(socket, dir \\ sessions_dir()) do
    hash = :sha256 |> :crypto.hash(socket) |> Base.encode16(case: :lower)

    with [path | _] <- Path.wildcard(Path.join(dir, "*.#{hash}.key")),
         {:ok, body} <- File.read(path),
         {:ok, %{"peerToken" => token}} when is_binary(token) <- Jason.decode(body) do
      token
    else
      _ -> nil
    end
  end

  defp sessions_dir do
    config =
      Application.get_env(:workflow, :claude_config_dir) ||
        System.get_env("CLAUDE_CONFIG_DIR") || Path.expand("~/.claude")

    Path.join(config, "sessions")
  end

  defp connect(socket),
    do: Application.get_env(:workflow, :connect, &connect_local/1).(socket)

  defp connect_local(socket) do
    :gen_tcp.connect(
      {:local, String.to_charlist(socket)},
      0,
      [:binary, active: false],
      @connect_timeout_ms
    )
  end
end
