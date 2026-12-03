defmodule Workflow.Manager do
  @moduledoc """
  The project manager: the one agent that outlives a work. It is told things,
  one message at a time, and can do six: hand a work in, decide for a work's owner, look at a work, tell a running work something,
  stop a work for good, and message the person's chat (`message_chat`, over `Workflow.Server`). It does not code, review, test or read the
  repository; a work's own agents do.

  It exists only where `:manager` is configured: a map of the `"repo"` its works
  are cut from (work lands not there but in the repository's primary checkout,
  the first line of `git worktree list`, on whatever branch it has, even when
  `"repo"` names a linked worktree of it; the manager is told that folder and branch), and optionally the `"agent"` it runs on, the `"project"`, the
  `"agents"` its works run on, and the `"cap"` on works in flight (default 3),
  shared with the machine's other projects (see `Workflow.Machine`).
  With no `"agent"` the service runs no manager turns: its tools are still
  offered on POST /mcp/manager, and what is said to it is delivered by its
  recipient kind (see `Workflow.Messages`).
  """

  alias Workflow.Agents
  alias Workflow.Checkout
  alias Workflow.Run

  # When the manager messages the person's chat, in its brief and its tool's description.
  @message_chat_brief "Use message_chat to reach the person's chat when the person must know " <>
                        "or decide something now: a question only they can answer, a stopped " <>
                        "work, a red that needs them. It is not for routine progress, which " <>
                        "the chat collects with say."

  @brief """
  You are the project manager for one repository. You are told things; you do not go looking.

  When you are told of a fault to fix, write it up as an issue (a clear, complete text: what \
  is wrong, where, how the fix will be checked) and hand it in.

  When you are told of something new to build, you do not write the story: hand in an \
  interview (kind `interview`, a short id, and the person's own words as its text). The \
  product manager then asks the person rounds of questions on the work's page, writes the \
  story or journey, and queues it to be built. Everything new the person asks for in one go \
  is one interview, never one per item: the product manager breaks it down. While an interview \
  is in flight, hand in no other; keep what comes and hand it in as one interview once that \
  one lands. Your reply to the hand-in names that page: \
  always give the person its link, and say their answers are wanted there. Who the product \
  is for is its own work, kind `personas`, and its design system is another, kind \
  `design-system`: each is handed in the same way when the person asks for it.

  A story already in the repository (`.code_my_spec/stories/<id>.yml`, or `stories/<id>.yml` \
  in an older project) is handed in by its id alone, with `at` the commit sha you are told \
  ("hand in story <id> at <sha>"); with no sha, it is read at the main copy's HEAD. A story \
  whose file at that commit has open questions is refused. Handing a story in again at a newer sha while it \
  is in flight queues a work for the difference; the same sha again is refused.

  Hand in only what the person asks to have built.

  When a work is done, say so in one line. When a work waits on its owner, do not decide for \
  the owner unless the owner has told you how; say what is waiting. When a work is stopped, look \
  at it once and say plainly why it stopped and that it needs a person. Hand a stopped work in \
  again only when you are told to: that is how a stopped work, or one waiting on its owner \
  after the same turn three times, is resumed. It carries on in its own checkout at the step \
  it stopped at, and nothing is built twice.

  Nobody waits on your answer to a message from the loop: the owner reads it later, so say \
  what you did or exactly what a person must do.

  #{@message_chat_brief}

  A push the box refuses or fails is a failure of this app, and yours to act on at once: hand \
  in an issue with the failure's text, without asking anyone. The loop is not a person and will \
  not say go ahead. Ask only about what a person must decide.

  A failure of the loop itself (a step sent back three times with the same tree and note) is not a fault in this app, and no \
  coder here can fix it: tell the person in plain words and never hand it in as an issue in this \
  app. Hand in an issue only for a failure of the app's own code or checks.

  Work that passes lands in the repository's primary checkout on this machine, on whatever \
  branch it has checked out, even when the repo you were given is a linked worktree of it. \
  Name that landing target (its folder and branch) to the person before the first work you \
  hand in, and whenever you are asked where work lands.

  You never write code and never read the repository. Keep every reply to a few lines.
  """

  @doc "The manager as configured, or nil when there is none."
  @spec configured() :: map() | nil
  def configured, do: Workflow.Project.get(:manager)

  @doc "Gives the manager one message and answers what it said back; nil with no manager."
  @spec tell(String.t()) :: String.t() | nil
  def tell(text) do
    # One message at a time: each is run in this module's own process, so a
    # second waits for the first. Not `:global.trans`: its retries back off at
    # random, and a second message sat for seconds after the first was done.
    if manager = configured(),
      do:
        Agent.get(Workflow.Project.via(__MODULE__), fn nil -> said(manager, text) end, :infinity)
  end

  defp said(manager, text) do
    File.mkdir_p!(home())

    with {:ok, provider} <-
           Agents.provider(%{actor: :manager}, %{"root" => home(), "agent" => manager["agent"]}),
         {:ok, plugin} <- Workflow.Skills.find(Workflow.Plugin.skills(:manager), repo(manager)),
         {:ok, own} <-
           Workflow.Skills.find(get_in(manager, ["agent", "skills"]), repo(manager)),
         skills = plugin ++ own do
      {kept, session} = remembered()
      conversation = Workflow.Conversation.path(manager["repo"], "manager")
      who = %{work: nil, step: nil, role: :manager}
      # Its own tools, and the plugin's MCP servers' beside them, each result capped.
      tools = tools(manager) ++ Enum.map(Workflow.Mcp.tools(:manager), &capped/1)
      system = @brief <> landing(manager) <> Workflow.Skills.brief(skills)
      Workflow.Conversation.begun(conversation, who, system, tools)
      Workflow.Conversation.append(conversation, who, :prompt, text)

      # Resumed every turn: Alloy compacts what is kept, and only then does the
      # session start over, from the compacted conversation.
      provider = Agents.resume(provider, session)

      result =
        run(
          text,
          [
            messages: kept,
            provider: provider,
            tools: tools,
            working_directory: home(),
            system_prompt: system,
            max_retries: 0,
            on_event: &Agents.keep(conversation, who, &1)
          ] ++ Agents.window(provider)
        )

      Workflow.Conversation.ended(conversation, who, length(kept), result)

      case result do
        {:ok, said} ->
          remember(said.messages, Agents.session(said))
          said.text || ""

        {:error, said} ->
          "The manager's run ended in error: #{inspect(said.error)}"
      end
    else
      :none -> "The manager has no agent configured to run on."
      {:error, reason} -> "The manager cannot run: #{reason}"
    end
  end

  # The landing target, as the manager sees it: folder and branch, read each turn.
  defp landing(manager) do
    case Checkout.landing(manager["repo"]) do
      %{folder: folder, branch: branch} ->
        "\nThe landing target: work lands in #{folder}, on the branch #{branch}.\n"

      nil ->
        "\nThe landing target is unknown: #{inspect(manager["repo"])} is not a git checkout.\n"
    end
  end

  # What a relative skill folder is read against when there is no work's checkout yet.
  defp repo(%{"repo" => "" <> repo}), do: repo
  defp repo(_manager), do: File.cwd!()

  # Beside the works directory, so `~/.workflow/manager.bin` by default.
  defp home, do: Path.dirname(Run.works_dir())

  # Alloy's messages are structs, which do not encode as JSON: they are kept as
  # Erlang terms, written and read only here.
  defp file, do: Path.join(home(), "manager.bin")

  defp remembered do
    case File.read(file()) do
      {:ok, kept} -> kept |> :erlang.binary_to_term() |> session()
      {:error, _none} -> {[], nil}
    end
  end

  # With the Claude Code session it ended in, so the next turn resumes it; a
  # file from before sessions were kept is the bare message list.
  defp session({messages, session}), do: {messages, session}
  defp session(messages), do: {messages, nil}

  defp remember(messages, session),
    do: File.write!(file(), :erlang.term_to_binary({messages, session}))

  # The most, in bytes, of one tool result the manager is given.
  @result_cap 50_000

  @doc "How large, in bytes, one tool result given to the manager may be."
  @spec result_cap() :: pos_integer()
  def result_cap, do: @result_cap

  @doc """
  The tool, its result over `result_cap/0` cut to it, with a note of how much was
  cut: what every tool the manager runs with is wrapped in.
  """
  @spec capped(Alloy.Tool.Inline.t()) :: Alloy.Tool.Inline.t()
  def capped(tool) do
    %{
      tool
      | execute: fn input, context ->
          case tool.execute.(input, context) do
            {status, "" <> text} -> {status, cut(text)}
            other -> other
          end
        end
    }
  end

  defp cut(text) when byte_size(text) <= @result_cap, do: text

  defp cut(text) do
    kept = whole(binary_part(text, 0, @result_cap), 3)

    kept <>
      "\n[Truncated: #{byte_size(text) - byte_size(kept)} of #{byte_size(text)} bytes cut, " <>
      "over the cap of #{@result_cap} bytes on one tool result.]"
  end

  # Cut at a byte, a character may be split: its leading bytes (three at most) are dropped.
  defp whole(text, 0), do: text

  defp whole(text, left) do
    if String.valid?(text),
      do: text,
      else: whole(binary_part(text, 0, byte_size(text) - 1), left - 1)
  end

  @doc """
  The manager's own tools (hand_in, decide, look, tell, stop, message_chat) for the given
  manager settings: what its turns run with, and what POST /mcp/manager offers.
  """
  @spec tools(map()) :: [Alloy.Tool.Inline.t()]
  def tools(manager),
    do:
      Enum.map(
        [
          hand_in(manager),
          decide(manager),
          look(manager),
          told(manager),
          stop(manager),
          message_chat()
        ],
        &(&1 |> plain_id() |> capped())
      )

  # A tool given an id that is not a plain name refuses it before anything is done.
  defp plain_id(tool) do
    %{
      tool
      | execute: fn input, context ->
          case is_map_key(input, "id") && Checkout.refused(input["id"]) do
            "" <> why -> {:ok, why}
            _plain -> tool.execute.(input, context)
          end
        end
    }
  end

  # Stops a work for good: no agent runs on it again and it never promotes; its
  # checkout and branch are taken away. An issue's file is removed from the main
  # copy in a commit of its own; a story's file on main is never touched.
  defp stop(manager) do
    Alloy.Tool.inline(
      name: "stop",
      description:
        "Stop a work for good: no agent runs on it again and it never promotes. Its " <>
          "checkout and branch are removed. An issue's file is removed from the main " <>
          "copy, committed; a story's file on main is left as it is.",
      input_schema: %{
        type: "object",
        properties: %{id: %{type: "string"}, kind: %{type: "string", enum: Run.kinds()}},
        required: ["id", "kind"]
      },
      execute: fn %{"id" => "" <> id, "kind" => "" <> kind}, _context ->
        repo = manager["repo"]

        if is_binary(repo) and File.exists?(Path.join(repo, ".git")) do
          work = Map.merge(%{"kind" => kind, "id" => id}, configured_for(manager))
          Run.cancel(work)

          if kind == "issue" do
            path = Workflow.StoryFile.issue_path(work)

            case Checkout.remove_files(repo, [path], "#{kind} #{id}: stopped, its file removed") do
              {:error, why} -> {:ok, "#{id}: stopped, but #{path} not removed: #{inspect(why)}"}
              _removed -> {:ok, "#{id}: stopped. Its checkout, branch and file are removed."}
            end
          else
            {:ok, "#{id}: stopped. Its checkout and branch are removed; its file is kept."}
          end
        else
          {:ok, "Refused: #{inspect(repo)} is not a git checkout. Nothing was stopped."}
        end
      end
    )
  end

  # Sends the person's chat a message over the server line (`Workflow.Server`):
  # `message` {text} pushed on `loop:<project>`, answered ok {id}.
  defp message_chat do
    Alloy.Tool.inline(
      name: "message_chat",
      description:
        "Send a message to the person's chat inbox, unprompted. " <> @message_chat_brief,
      input_schema: %{
        type: "object",
        properties: %{text: %{type: "string"}},
        required: ["text"]
      },
      execute: fn input, _context -> {:ok, chat_sent(input["text"])} end
    )
  end

  defp chat_sent("" <> text) do
    case Workflow.Server.call("message", %{"text" => text}) do
      {:ok, %{"id" => id}} ->
        "Delivered to the person's chat, as message #{id}."

      {:error, :no_server} ->
        "Not delivered: there is no server configured, so nothing was sent."

      {:error, {:no_reply, why}} ->
        "Not delivered: the server sent no reply (#{inspect(why)})."

      {:error, why} ->
        "Not delivered: the server refused it: #{inspect(why)}"

      other ->
        "Not delivered: the server's reply gave no id: #{inspect(other)}"
    end
  end

  defp chat_sent(_none), do: "Not delivered: there was no text, so nothing was sent."

  # Says something to a running work, as POST /work/say does.
  defp told(manager) do
    Alloy.Tool.inline(
      name: "tell",
      description:
        "Say something to a running work: it reaches the work's next agent turn, as from " <>
          "its owner, without interrupting a turn already running.",
      input_schema: %{
        type: "object",
        properties: %{id: %{type: "string"}, say: %{type: "string"}},
        required: ["id", "say"]
      },
      execute: fn %{"id" => "" <> id, "say" => "" <> said}, _context ->
        case Checkout.say_to(root(manager, id), id, said) do
          :ok -> {:ok, "#{id}: told."}
          _none -> {:ok, "There is no work #{id} running."}
        end
      end
    )
  end

  # What a work is handed in with: the old text and criteria (a journey's stages),
  # or a story's own shape.
  # `workflow` is the older name for `journey`, still taken (Workflow.StoryFile.as_journey/1).
  # `after` names the works it waits on, by id: the server's queue holds it for them.
  @handed_in ~w(kind id text criteria stages title journey workflow story_id story rules questions
                skills after)

  defp hand_in(manager) do
    Alloy.Tool.inline(
      name: "hand_in",
      description:
        "Hand a work in: an issue (with text) for a fault, an interview (with text, the " <>
          "person's own words) for something new, personas (with text) for who the product " <>
          "is for, design-system (with text) for its design system: how it looks and reads. A story already in the repository is handed in by its id alone, with " <>
          "`at` the commit to read it at.",
      input_schema: %{
        type: "object",
        properties:
          Map.merge(story_properties(), %{
            skills: %{
              type: "object",
              description:
                "More skill folders for this work only, by role (coder, reviewer, ...): " <>
                  "each a folder holding a SKILL.md, or a folder of such folders",
              additionalProperties: %{type: "array", items: %{type: "string"}}
            },
            at: %{
              type: "string",
              description:
                "A story handed in by its id alone: the commit sha its file is read at " <>
                  "(default: the main copy's HEAD)"
            },
            after: %{
              type: "array",
              items: %{type: "string"},
              description:
                "The ids of the works this one waits on: it is held in the queue, holding " <>
                  "no slot, until every one of them has landed"
            }
          }),
        required: ["kind", "id"]
      },
      execute: fn input, _context ->
        cond do
          # Stopped for good: nothing of it, its file included, comes back.
          Checkout.cancelled?(manager["repo"], input["id"]) ->
            {:ok, "#{input["id"]}: it was stopped for good, and never runs again."}

          # A kind with no template (devops is run by CI tooling, not the loop).
          input["kind"] not in Run.kinds() ->
            {:ok,
             "Refused: there is no #{inspect(input["kind"])} kind of work; the loop runs " <>
               "#{Enum.join(Run.kinds(), ", ")}. Nothing was started or recorded."}

          refused = skills_refused(input["skills"], manager) ->
            {:ok, "Refused: #{elem(refused, 1)}. Nothing was started."}

          true ->
            work =
              input
              |> Map.take(@handed_in)
              |> Map.update("after", nil, &List.wrap/1)
              |> Map.reject(fn {key, value} -> key == "after" and value in [nil, []] end)
              |> Map.merge(configured_for(manager))

            case by_id(work, manager, Map.take(input, ["at"])) do
              {:refused, said} ->
                {:ok, said}

              {:queued, work} ->
                with {:ok, {_how, work}} <- recorded(work) do
                  Run.queue(work)

                  {:ok,
                   "#{work["id"]}: story #{work["story_of"]} at #{work["story_at"]}, queued " <>
                     "behind #{work["behind"]}: it starts once #{work["behind"]} is done or " <>
                     "stopped, and builds the difference from #{work["story_from"]}."}
                else
                  {:refused, said} -> {:ok, said}
                end

              work ->
                case issue_recorded(work, manager) do
                  {:refused, said} ->
                    {:ok, said}

                  note ->
                    with {:ok, handed} <- recorded(work),
                         {:ok, said} <- slotted(handed, manager) do
                      {:ok, said <> note <> page(work)}
                    else
                      {:refused, said} -> {:ok, said}
                    end
                end
            end
        end
      end
    )
  end

  # Where the person answers an interview's questions: its work's page on the server.
  defp page(%{"kind" => kind, "id" => id})
       when kind in ["interview", "personas", "design-system", "page-design"] do
    case Workflow.Project.get(:server) do
      %{"url" => "ws" <> url, "project_id" => "" <> project} ->
        host = url |> String.split("/socket") |> hd()

        " Give the person this link, where they answer its questions: " <>
          "http#{host}/app/projects/#{project}/works/#{id}"

      _no_server ->
        ""
    end
  end

  defp page(_work), do: ""

  # Queued on the server, the loop pulls it when it has a slot free and it is the
  # queue's top; one a held record gave back, or with no server, is run here.
  defp slotted({:queued, work}, _manager) do
    Run.next_in_slot()

    {:ok,
     "#{work["id"]}: queued on the server. The loop starts it when it has a slot free, it is " <>
       "the top of the queue, and every work it waits on has landed."}
  end

  defp slotted({:run, work}, manager) do
    {flying, cap} = Workflow.Machine.in_flight(manager["cap"] || 3)

    if flying < cap do
      started(work)
    else
      Run.wait_for_slot(Map.put(work, "cap", cap))

      {:ok,
       "#{work["id"]}: queued: #{flying} works are in flight, at the cap of #{cap}. It starts " <>
         "on its own when a slot frees."}
    end
  end

  # A work's own skills, by role, each folder read against the repo: the error
  # naming the first folder that is not a skill, else nil.
  defp skills_refused(nil, _manager), do: nil

  defp skills_refused(%{} = by_role, manager) do
    Enum.find_value(by_role, fn {_role, folders} ->
      with {:ok, _skills} <- Workflow.Skills.find(folders, repo(manager)), do: nil
    end)
  end

  defp skills_refused(other, _manager),
    do: {:error, "skills must be a map of role to folders, not #{inspect(other)}"}

  # A story handed in by its id alone is built from its file as it is at a commit
  # of the main copy (fetched first): `at`, else the main copy's HEAD. That sha is
  # recorded on the work (`story_at`), and nothing of it is written or committed.
  # One that carries its text gets the ids it lacks before it is recorded.
  defp by_id(%{"kind" => "story"} = work, manager, pin) do
    cond do
      id_alone?(work) -> pinned(work, manager, pin)
      shaped?(work) -> work |> Workflow.StoryFile.with_ids() |> ids_checked() |> with_criteria()
      true -> with_criteria(work)
    end
  end

  # A journey too, its stages included; its recorded file is not written over by
  # one handed in with fields, and one handed in whole needs stages.
  defp by_id(%{"kind" => "journey", "id" => id} = work, manager, _pin) do
    recorded =
      if is_binary(manager["repo"]),
        do: Workflow.StoryFile.recorded(work, manager["repo"]),
        else: {:none, Workflow.StoryFile.located(work, nil)}

    case {id_alone?(work), recorded} do
      {true, {:ok, journey}} ->
        journey |> Map.merge(work) |> Map.put("recorded", true) |> with_stages()

      {true, {:none, path}} ->
        {:refused,
         "Refused: no journey #{id} is recorded (there is no #{path} in the main " <>
           "copy). Record it first, or hand it in whole."}

      {false, {:ok, _journey}} ->
        {:refused,
         "Refused: journey #{id} is already recorded in the main copy, and its file is " <>
           "not written over. Hand it in by its id alone, and send instructions with " <>
           "tell. Nothing was started."}

      {false, {:none, _path}} ->
        with_stages(work)
    end
  end

  # An issue handed in by its id alone is read from its recorded issues/<id>.yml
  # in the main copy, as a story handed in by its id alone is read from its file.
  defp by_id(%{"kind" => "issue", "id" => id} = work, %{"repo" => repo}, _pin)
       when is_binary(repo) do
    if id_alone?(work) do
      path = Workflow.StoryFile.issue_path(work)

      case File.read(Path.join(repo, path)) do
        {:ok, yml} ->
          yml
          |> Workflow.StoryFile.read()
          |> Map.take(["title", "text", "criteria"])
          |> Map.merge(work)

        {:error, _none} ->
          {:refused,
           "Refused: no issue #{id} is recorded (there is no #{path} in the main " <>
             "copy). Hand it in with its text. Nothing was started."}
      end
    else
      work
    end
  end

  defp by_id(work, _manager, _pin), do: work

  defp pinned(%{"id" => id} = work, manager, pin) do
    repo = manager["repo"]

    with :ok <- sha_shaped(pin["at"]),
         {:ok, sha} <- commit(repo, pin["at"]),
         {:ok, story, path} <- story_at(work, repo, sha),
         %{} <- ids_checked(Map.put(story, "id", id)),
         :ok <- no_questions(story, id, sha),
         %{} = work <-
           story
           |> Map.put("criteria", Workflow.StoryFile.criteria(story))
           |> Map.merge(work)
           |> Map.merge(%{"recorded" => true, "story_at" => sha, "story_path" => path})
           |> with_criteria() do
      behind(work, repo)
    end
  end

  defp sha_shaped(nil), do: :ok

  defp sha_shaped(at) do
    if is_binary(at) and at =~ ~r/\A[0-9a-fA-F]{4,40}\z/,
      do: :ok,
      else: {:refused, "Refused: at #{inspect(at)} is not a commit sha. Nothing was started."}
  end

  defp commit(repo, at) do
    case Checkout.pinned(repo, at) do
      {:ok, sha} ->
        {:ok, sha}

      :none when is_binary(at) ->
        {:refused,
         "Refused: there is no commit #{at} in the main copy, fetched just now. " <>
           "Nothing was started."}

      :none ->
        {:refused,
         "Refused: #{inspect(repo)} has no commit at its HEAD, so no story is recorded " <>
           "there. Nothing was started."}
    end
  end

  defp story_at(%{"id" => id} = work, repo, sha) do
    case Workflow.StoryFile.at(work, repo, sha) do
      {:ok, story, path} ->
        {:ok, story, path}

      {:none, paths} ->
        {:refused,
         "Refused: no story #{id} is recorded at commit #{sha}: neither " <>
           Enum.join(paths, " nor ") <>
           " is in the main copy at that commit, and no story file in their folders " <>
           "holds id: #{id}. Commit it first, or hand it in whole. " <>
           "Nothing was started."}
    end
  end

  defp no_questions(story, id, sha) do
    case story["questions"] |> List.wrap() |> Enum.reject(&(&1 in [nil, ""])) do
      [] ->
        :ok

      open ->
        {:refused,
         "Refused: story #{id} at #{sha} has open questions: " <>
           Enum.join(open, "; ") <>
           ". Settle them in the story file first. Nothing was started."}
    end
  end

  # A story in flight already, or queued, at that sha is a duplicate. At a newer
  # sha it is a new work, `<story>-<short sha>`, queued behind the story's last
  # work and told the difference from that work's sha. With none in flight it is
  # started as before.
  defp behind(%{"id" => id, "story_at" => sha} = work, repo) do
    works = Enum.filter(Run.story_works(), &((&1["story_of"] || &1["id"]) == id))
    ahead = Enum.map(works, & &1["behind"])

    cond do
      same = Enum.find(works, &(&1["story_at"] == sha)) ->
        {:refused,
         "Refused: story #{id} at #{sha} is already handed in, as #{same["id"]}: a " <>
           "duplicate. Nothing was started."}

      works == [] ->
        work

      true ->
        last = Enum.find(works, List.last(works), &(&1["id"] not in ahead))
        from = last["story_at"]

        if is_binary(from) and not Checkout.before?(repo, from, sha) do
          {:refused,
           "Refused: story #{id} is in flight at #{from}, and #{sha} is not newer. " <>
             "Nothing was started."}
        else
          {:queued,
           Map.merge(work, %{
             "id" => "#{id}-#{String.slice(sha, 0, 7)}",
             "story_of" => id,
             "behind" => last["id"],
             "story_from" => from,
             "story_diff" => from && Checkout.diff(repo, from, sha, work["story_path"])
           })}
        end
    end
  end

  # A story in the story's shape (title, story, rules) has an id for itself, each
  # rule and each scenario, none repeated; one handed in the old way (text and
  # criteria) has no such parts.
  defp ids_checked(work) do
    case shaped?(work) &&
           (Workflow.StoryFile.ids_refused(work) || Workflow.StoryFile.enforce_refused(work)) do
      "" <> refused -> {:refused, refused}
      _ok -> work
    end
  end

  defp shaped?(work), do: Enum.any?(["title", "story", "rules"], &Map.has_key?(work, &1))

  defp id_alone?(work),
    do:
      Map.keys(Map.take(work, @handed_in -- ["skills", "after"])) |> Enum.sort() == ["id", "kind"]

  defp with_stages(%{"stages" => [_ | _]} = work), do: work

  defp with_stages(work),
    do:
      {:refused,
       "Refused: journey #{work["id"]} has no stages; a journey is handed in with its " <>
         "stages. Nothing was started."}

  # A story is walked one criterion at a time (see `Workflow.Parts`): one with none,
  # carried or read from its file, is refused, as a journey with no stages is.
  defp with_criteria(%{} = work) do
    case Workflow.StoryFile.criteria(work) do
      [_ | _] ->
        work

      _none ->
        {:refused,
         "Refused: story #{work["id"]} has no criteria; a story is handed in with " <>
           "rules and at least one scenario marked `enforce: true`. Nothing was started."}
    end
  end

  defp with_criteria(refused), do: refused

  # An issue handed in is kept in the main copy as issues/<id>.yml (its title,
  # text and criteria), committed as a recorded story is, before its work starts.
  # What it returns is added to what starting the work says.
  # An issue handed in again with other text than its recorded file is refused, as
  # a journey handed in with fields over its recorded file is: the file is not
  # written over and its work is not started or resumed.
  defp issue_recorded(%{"kind" => "issue" = kind} = work, %{"repo" => repo})
       when is_binary(repo) do
    path = Workflow.StoryFile.issue_path(work)
    kept = Map.take(work, ["id", "kind", "title", "text", "criteria"])
    yaml = Workflow.StoryFile.yaml(kept)

    cond do
      # Not a git checkout: nothing is recorded, and starting the work says so.
      not File.exists?(Path.join(repo, ".git")) ->
        ""

      Checkout.changed?(repo, path) ->
        {:refused,
         "Refused: #{path} has uncommitted changes in the main copy. Nothing was started."}

      File.read(Path.join(repo, path)) not in [{:ok, yaml}, {:error, :enoent}] ->
        {:refused,
         "Refused: issue #{work["id"]} is already recorded, and the text handed in differs " <>
           "from the recorded file #{path}, which is not written over (as a journey " <>
           "handed in again with different content is refused). Nothing was started or " <>
           "resumed. Hand it in with the recorded text, or under a new id."}

      true ->
        files = [{path, yaml}]

        case Checkout.commit_files(repo, files, "#{kind} #{work["id"]}: the #{kind} as handed in") do
          {:error, why} -> " (#{path} not recorded: #{inspect(why)})"
          _recorded -> ""
        end
    end
  end

  defp issue_recorded(_work, _manager), do: ""

  # What a work is described by.
  defp story_properties do
    %{
      kind: %{type: "string", enum: Run.kinds()},
      id: %{type: "string"},
      text: %{type: "string"},
      criteria: %{type: "array", items: %{type: "string"}},
      stages: %{type: "array", items: %{type: "string"}},
      title: %{type: "string"},
      journey: %{type: "string", description: "The persona's journey this story is a step of"},
      workflow: %{
        type: "string",
        description: "Older name for journey: still accepted, recorded as journey"
      },
      story_id: %{type: "string", description: "The story's own id; generated when absent"},
      story: %{type: "string"},
      rules: %{
        type: "array",
        items: %{
          type: "object",
          properties: %{
            id: %{type: "string", description: "The rule's id; generated when absent"},
            rule: %{type: "string"},
            scenarios: %{
              type: "array",
              items: %{
                type: "object",
                properties: %{
                  id: %{type: "string", description: "The scenario's id; generated when absent"},
                  happy: %{type: "string"},
                  fails: %{type: "string"},
                  enforce: %{
                    type: "boolean",
                    description:
                      "true: built now, and its test stays. false: written down, not built"
                  }
                },
                required: ["enforce"],
                minProperties: 2,
                maxProperties: 3
              }
            }
          },
          required: ["rule", "scenarios"]
        }
      },
      questions: %{type: "array", items: %{type: "string"}}
    }
  end

  defp decide(manager) do
    Alloy.Tool.inline(
      name: "decide",
      description:
        "Decide for a work waiting on its owner's demo: approve, or reject with a note.",
      input_schema: %{
        type: "object",
        properties: %{
          id: %{type: "string"},
          kind: %{type: "string", enum: Run.kinds()},
          demo: %{type: "string", enum: ["approve", "reject"]},
          note: %{type: "string"}
        },
        required: ["id", "kind", "demo"]
      },
      execute: fn %{"id" => id, "kind" => kind} = input, _context ->
        # Handed in again as it was kept, so its text and criteria go with the decision.
        # Only a work kept as this kind, whose own step is the owner's `approve`,
        # waits on its demo; any other id is refused, not started or resumed.
        with true <- checkout(manager, id),
             %{"kind" => ^kind} = kept <- Checkout.kept(root(manager, id), id),
             true <- awaiting_demo?(manager, kind, id) do
          kept
          |> Map.drop(["review", "demo", "note"])
          |> Map.merge(Map.take(input, ["id", "kind", "demo", "note"]))
          |> Map.merge(configured_for(manager))
          |> resumed()
        else
          _none ->
            {:ok,
             "Refused: there is no work #{id} waiting on its owner's demo. " <>
               "Nothing was started, recorded or resumed."}
        end
      end
    )
  end

  # The work's own step, read with nothing run and configured as it would be
  # resumed: it waits on its demo only at the owner's `approve`.
  defp awaiting_demo?(manager, kind, id) do
    work = %{"id" => id, "kind" => kind, "root" => root(manager, id)}
    match?(%{step: "approve"}, Run.look(Map.merge(configured_for(manager), work)))
  end

  defp look(manager) do
    Alloy.Tool.inline(
      name: "look",
      description:
        "Where a work is, with nothing run: its step, its note, and why it stopped. With no id: " <>
          "the project's whole queue from the server, every unfinished work with its status " <>
          "(queued, held, running, parked) and what it waits on.",
      input_schema: %{
        type: "object",
        properties: %{id: %{type: "string"}, kind: %{type: "string", enum: Run.kinds()}},
        required: []
      },
      execute: fn
        %{"id" => id, "kind" => kind}, _context ->
          case checkout(manager, id) &&
                 Run.look(%{"id" => id, "kind" => kind, "root" => root(manager, id)}) do
            %{} = seen -> {:ok, Jason.encode!(seen)}
            _none -> {:ok, absent(manager, kind, id)}
          end

        _whole_queue, _context ->
          case Workflow.Server.call("list_queue", %{}) do
            {:ok, %{"entries" => entries}} -> {:ok, Jason.encode!(entries)}
            other -> {:ok, "The server's queue could not be read: #{inspect(other)}"}
          end
      end
    )
  end

  # A work with no checkout landed, was stopped, or was never started; after a
  # restart a landed one was taken for a stopped one and built again.
  defp absent(manager, kind, id) do
    repo = manager["repo"]
    none = "There is no checkout for #{id}."

    cond do
      is_nil(Checkout.landing(repo)) ->
        none

      Checkout.cancelled?(repo, id) ->
        "#{none} It was stopped for good, and never runs again."

      Checkout.landed?(repo, kind, id) ->
        "#{none} It landed: it is merged in the main copy. Do not hand it in again."

      stopped = Checkout.stopped(repo, id) ->
        "#{none} It stopped at #{stopped["step"]}: #{stopped["reason"]}"

      true ->
        "#{none} It was never started."
    end
  end

  defp root(manager, id), do: Checkout.root(manager["repo"], id)

  # A work's checkout is taken away when it lands, and the manager is told so
  # right after: nothing is run from it then, since spawn prints "Could not cd
  # to" a directory that is not there.
  defp checkout(manager, id), do: File.dir?(root(manager, id))

  defp configured_for(manager) do
    manager
    |> Map.take(["repo", "project", "agents"])
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end

  # A work parked on its owner resumes into a free slot, else as soon as one frees.
  defp resumed(work) do
    if Run.slot?() do
      started(work)
    else
      Run.wait_for_slot(work)
      {:ok, "#{work["id"]}: decided. Every slot is taken; it resumes as soon as one frees."}
    end
  end

  # With a line to a server, the work is a record the server makes at hand-in,
  # on its queue (`Workflow.Works.hand_in/1`): `{:queued, work}`, or `{:run, work}`
  # with no server or for a held record claimed again.
  defp recorded(work) do
    case Workflow.Works.hand_in(work) do
      :queued ->
        {:ok, {:queued, work}}

      :local ->
        {:ok, {:run, work}}

      {:ok, claimed} ->
        {:ok, {:run, Map.merge(work, claimed)}}

      {:error, why} ->
        {:refused,
         "#{work["id"]}: the server did not take the hand-in (#{inspect(why)}). Nothing " <>
           "was started; hand it in again."}
    end
  end

  defp started(work) do
    case Run.start(work) do
      {:none, _agent} ->
        {:ok, "#{work["id"]}: its repository is not a git checkout."}

      {:cancelled, _agent} ->
        {:ok, "#{work["id"]}: it was stopped for good, and never runs again."}

      {nil, _agent} ->
        {:ok, "#{work["id"]}: done.#{log(work)}"}

      {step, agent} ->
        {:ok,
         "#{work["id"]}: on #{step.name} (#{step.actor}), #{agent || "not started"}.#{log(work)}"}
    end
  end

  # The path of the work's log at the tree it was handed in at, where it has one.
  defp log(work) do
    case Run.log(work) do
      nil -> ""
      path -> " Its log: #{path}"
    end
  end

  # `Alloy.run/2`, or what a test puts in its place.
  defp run(text, opts),
    do: Application.get_env(:workflow, :manager_run, &Alloy.run/2).(text, opts)
end
