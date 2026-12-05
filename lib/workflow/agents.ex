defmodule Workflow.Agents do
  @moduledoc """
  One agent's step: one `Alloy.run` in the checkout, with Alloy's own tools. The
  template says what kind of agent it is; the work says what it runs on. A key
  is in that one call and kept nowhere.

  An agent lasts as long as its work: each kind of agent on a work carries on
  its own conversation from step to step, so a coder sent back by a review
  resumes where it was. When the work is done they are forgotten.

  An agent whose template says `persistent` (the product manager) is instead one
  conversation for the project, carried from work to work and kept in a file,
  so it knows what it learned and decided before. It is resumed, never briefed
  again: what a compaction dropped it reads back from its own notes.
  """

  require Logger

  alias Workflow.Checkout
  alias Workflow.StaticReview

  # Said to every agent that writes, whatever its template: seen live, a scratch file
  # force-added under an ignored folder left the work dirty after the next test run.
  @writer "\n\nNever add a path git ignores: no `git add -f`, nothing under a folder .gitignore names."

  @tools %{
    read: Alloy.Tool.Core.Read,
    edit: Alloy.Tool.Core.Edit,
    write: Workflow.Write,
    bash: Alloy.Tool.Core.Bash
  }

  @doc "What this kind of agent runs on: its own (`agents`, by the step's actor), else everyone's."
  @spec provider(Workflow.step(), map()) ::
          {:ok, {module(), map()}} | :none | {:error, String.t()}
  def provider(step, %{"root" => root} = work) do
    case get_in(work, ["agents", to_string(step.actor)]) || product(step, work) || work["agent"] do
      %{"provider" => "claude-code"} = named ->
        # This machine's own `claude` login. Alloy compacts the conversation; the
        # CLI compacting its own copy too would leave the two apart.
        config = %{
          model: named["model"] || "claude-sonnet-5-5",
          workdir: root,
          env: [{"DISABLE_AUTO_COMPACT", "1"}]
        }

        {:ok, {AlloyClaudeCode, config}}

      %{"provider" => "anthropic", "key" => "" <> key} = named ->
        config = %{api_key: key, model: named["model"] || "claude-sonnet-5-5"}
        {:ok, {Alloy.Provider.Anthropic, config}}

      %{"provider" => "openai", "key" => "" <> key, "model" => "" <> model} ->
        {:ok, {Alloy.Provider.OpenAI, %{api_key: key, model: model}}}

      %{"provider" => provider} ->
        {:error, "#{provider} is not a provider this runs, or it wants a key or a model"}

      _none ->
        :none
    end
  end

  # The product manager and the designer, where the settings name none: the
  # coder's Claude Code, on the model John named for each (product: 2026-12-04).
  @models %{product: "claude-opus-5-5", designer: "claude-opus-4-7"}

  defp product(%{actor: actor}, work) when is_map_key(@models, actor) do
    with %{"provider" => "claude-code"} = coder <- get_in(work, ["agents", "coder"]),
         do: Map.put(coder, "model", @models[actor])
  end

  defp product(_step, _work), do: nil

  @doc """
  Runs the step's agent to the end of its turn. Answers what it decided, else
  `%{}`, with its final text as `"said"` when it had any, and the error the run
  ended in, else `nil`.
  """
  @spec run(Workflow.step(), map()) :: {map(), term() | nil}
  def run(step, work) do
    # A skill folder that went bad since it was checked ends the step, saying so.
    case skills(step, work) do
      {:ok, skills} -> run(step, work, Workflow.Skills.brief(skills))
      {:error, why} -> {%{}, why}
    end
  end

  # An agent whose template says `persistent` is one conversation for the whole
  # project, carried from work to work: its turns go one at a time, whichever
  # works they are for.
  defp run(%{agent: %{persistent: true}} = step, work, skills),
    do: :global.trans({{__MODULE__, lasting(step)}, self()}, fn -> turn(step, work, skills) end)

  defp run(step, work, skills), do: turn(step, work, skills)

  defp turn(%{agent: agent} = step, %{"id" => id, "root" => root} = work, skills) do
    {:ok, provider} = provider(step, work)
    {:ok, decided} = Agent.start_link(fn -> %{} end)

    {said, session, first?} = remembered(step, id)

    provider = provider |> settled(step, work) |> resume(session)
    snapshot = Checkout.snapshot(root, id)

    # `Alloy.run/2`, or what a test puts in its place.
    alloy_run = Application.get_env(:workflow, :alloy_run, &Alloy.run/2)

    # The turn, kept in the main copy's git directory as it happens.
    conversation = Workflow.Conversation.path(root, id)
    who = %{work: id, step: step.name, role: step.actor}
    # The work's own text goes on its first turn, wherever the conversation is.
    prompt = where(step, work) <> message(step, work, if(first?, do: [], else: said), snapshot)
    tools = tools(agent) ++ decide(agent, decided) ++ ask(agent, work)

    # A Claude Code agent also has the plugin's MCP servers, as Alloy runs its tools.
    tools =
      if match?({AlloyClaudeCode, _}, provider),
        do: tools ++ Workflow.Mcp.tools(step.actor),
        else: tools

    system = system(agent, skills)
    Workflow.Conversation.begun(conversation, who, system, tools)
    Workflow.Conversation.append(conversation, who, :prompt, prompt)

    result =
      alloy_run.(
        prompt,
        [
          messages: said,
          # One agent-browser session per work, shared by its agents; and the
          # plugin's env, as every recipe the loop runs has it, whatever the role.
          context: %{
            bash_env: Map.put(Map.new(Workflow.Plugin.env()), "AGENT_BROWSER_SESSION", id)
          },
          provider: provider,
          tools: tools,
          # A reviewer must decide; an agent that only may is not held to it. Nil,
          # not false: Alloy holds a turn open for any tool it is given here.
          until_tool: if(agent[:decides] == true, do: "decide"),
          working_directory: root,
          system_prompt: system,
          max_retries: 0,
          # Alloy's 25 ran out on a large codebase before the coder had changed a line.
          max_turns: 200,
          on_event: fn event ->
            watch(id, step, event)
            keep(conversation, who, event)
          end
        ] ++ window(provider)
      )

    Workflow.Conversation.ended(conversation, who, length(said), result)

    review = Agent.get(decided, & &1)
    Agent.stop(decided)

    # The turn's final words, so a turn that changed nothing still says why.
    review =
      case result do
        {:ok, %{text: "" <> text}} when text != "" -> Map.put(review, "said", text)
        _no_words -> review
      end

    with {_status, %{messages: messages} = ran} <- result,
         do: remember(step, id, messages, session(ran))

    Logger.info("[Workflow #{id}] #{step.name} ended: #{outcome(result)} #{inspect(review)}")

    case result do
      {:error, %{error: error}} -> {review, error}
      _ok -> {review, nil}
    end
  end

  # What the agent has said so far, the session it ended in, and whether this
  # is its first turn on the work.
  #
  # shortcut: a work's own conversations are this process's, so a restart starts
  # its agents cold; keep them with the work's results when that costs something.
  defp remembered(%{agent: %{persistent: true}} = step, id) do
    {said, session, works} =
      case File.read(lasting(step)) do
        {:ok, kept} -> :erlang.binary_to_term(kept)
        {:error, _none} -> {[], nil, []}
      end

    {said, session, id not in works}
  end

  defp remembered(step, id) do
    {said, session} =
      Agent.get(Workflow.Project.via(__MODULE__), &Map.get(&1, {id, step.actor}, {[], nil}))

    {said, session, said == []}
  end

  # A persistent agent's conversation is kept in a file beside the manager's, so
  # it outlives its works and the loop's restarts.
  #
  # TODO: a handoff-style compaction for this conversation. Today Alloy compacts
  # it like any other (`window/1`): a summary replaces the older turns and the
  # session starts over from it, so what the product manager knew of the project
  # is cut to whatever the summary kept. Accepted for now (John, 2026-12-04).
  # Wanted: at the window, the agent writes its own handoff (what it knows, what
  # each open work is waiting on, the person's standing preferences) and the next
  # session starts from that in full. The system prompt also changes between an
  # interview's turn and a personas turn in this one conversation: accepted.
  defp remember(%{agent: %{persistent: true}} = step, id, messages, session) do
    works =
      case File.read(lasting(step)) do
        {:ok, kept} -> kept |> :erlang.binary_to_term() |> elem(2)
        {:error, _none} -> []
      end

    File.mkdir_p!(Path.dirname(lasting(step)))

    File.write!(
      lasting(step),
      :erlang.term_to_binary({messages, session, Enum.uniq([id | works])})
    )
  end

  defp remember(step, id, messages, session),
    do:
      Agent.update(
        Workflow.Project.via(__MODULE__),
        &Map.put(&1, {id, step.actor}, {messages, session})
      )

  defp lasting(step),
    do: Path.join(Path.dirname(Workflow.Run.works_dir()), "#{step.actor}.bin")

  # One conversation wants one directory for `claude`, whichever checkout the
  # work is in: the main copy. Its tools still run in the work's checkout.
  defp settled({AlloyClaudeCode, config}, %{agent: %{persistent: true}}, %{"repo" => "" <> repo}),
    do: {AlloyClaudeCode, %{config | workdir: repo}}

  defp settled(provider, _step, _work), do: provider

  # A persistent agent is told which work each message is about, and where its
  # tools now run: nothing else says the checkout changed under it.
  defp where(%{agent: %{persistent: true}}, %{"id" => id, "root" => root} = work) do
    kind = if is_binary(work["kind"]), do: " (#{work["kind"]})", else: ""

    "This message is about the work #{id}#{kind}. Your tools now run in its checkout, " <>
      "#{root}, on its own branch: what another work wrote is here only once it landed.\n\n"
  end

  defp where(_step, _work), do: ""

  @doc "The tool modules an agent's template names."
  @spec tools(map()) :: [module()]
  def tools(agent), do: Enum.map(agent.tools, &@tools[&1])

  @doc "An agent's system prompt: its brief, what every writer is told, and its skills."
  @spec system(map(), String.t()) :: String.t()
  def system(agent, skills \\ ""),
    do: if(:write in agent.tools, do: agent.brief <> @writer, else: agent.brief) <> skills

  # This kind of agent's skills: the plugin's `skills/<role>`, its settings entry's
  # (the one it runs on), and what the work was handed in with for its role, read
  # against the checkout.
  defp skills(step, %{"root" => root} = work) do
    actor = to_string(step.actor)
    entry = get_in(work, ["agents", actor]) || work["agent"]
    own = if is_map(entry), do: entry["skills"]
    handed = if is_map(work["skills"]), do: work["skills"][actor]

    with {:ok, plugin} <- Workflow.Skills.find(Workflow.Plugin.skills(actor), root),
         {:ok, settings} <- Workflow.Skills.find(own, root),
         {:ok, more} <- Workflow.Skills.find(handed, root),
         do: {:ok, plugin ++ settings ++ more}
  end

  @support "You are Code My Spec support. A manager of a project that uses Code My Spec asks " <>
             "you a question. Answer it for that project from Code My Spec as it is here, then " <>
             "send the answer with the reply_to_support_thread tool: nothing else reaches the manager."

  @doc """
  A support session (a `start_support` push): the manager's agent, in the
  manager's repository, answers `question` for project `project_id` and replies
  with reply_to_support_thread on `thread_id`, resuming the Claude Code session
  `resume` when given. Not a work: no copy, branch, works file or slot. Answers
  the session's resume handle (its session id), else nil.
  """
  @spec support(map()) :: String.t() | nil
  def support(%{"project_id" => project, "thread_id" => thread, "question" => question} = ask) do
    manager = Workflow.Manager.configured() || %{}
    root = manager["repo"] || File.cwd!()

    case provider(%{actor: :support}, %{"root" => root, "agent" => manager["agent"]}) do
      {:ok, {module, config}} ->
        mcp = if module == AlloyClaudeCode, do: Workflow.Mcp.tools(:support), else: []
        alloy_run = Application.get_env(:workflow, :alloy_run, &Alloy.run/2)

        prompt =
          "Project #{project} asks: #{question}\n\nAnswer it for that project, then reply with " <>
            "reply_to_support_thread, with conversation_id #{thread}."

        result =
          alloy_run.(
            prompt,
            [
              provider: {module, resumed(config, ask["resume"])},
              tools: [@tools.read, @tools.bash] ++ mcp,
              working_directory: root,
              system_prompt: @support,
              max_retries: 0,
              max_turns: 200
            ] ++ window({module, config})
          )

        Logger.info("[Workflow support #{thread}] ended: #{elem(result, 0)}")

        case result do
          {_status, %{metadata: %{provider_state: %{session_id: "" <> handle}}}} -> handle
          _no_handle -> nil
        end

      other ->
        Logger.warning("[Workflow support #{thread}] not started: #{inspect(other)}")
        nil
    end
  end

  # A session resumed by its id: the new prompt is all that is sent to it.
  defp resumed(config, "" <> id) when id != "",
    do:
      Map.put(config, :provider_state, %{
        session_id: id,
        sent_upto: 0,
        prefix_hash: AlloyClaudeCode.Session.prefix_hash([])
      })

  defp resumed(config, _none), do: config

  @doc """
  A Claude Code provider carrying the session its last run ended in, so the next
  run goes out with `--resume` and only its new messages; any other unchanged.
  """
  @spec resume({module(), map()}, map() | nil) :: {module(), map()}
  def resume({AlloyClaudeCode, config}, %{session_id: "" <> _} = session),
    do: {AlloyClaudeCode, Map.put(config, :provider_state, session)}

  def resume(provider, _session), do: provider

  # The `claude` CLI holds 200k tokens, though Alloy takes the model's 1M window,
  # and Alloy counts four bytes a token where a transcript runs nearer 2.4. So
  # 80k as Alloy counts compacts at about 120k real. A miss is a refused prompt,
  # which Alloy compacts and retries.
  #
  # Any edit to the history starts a fresh, uncached session, so compaction
  # always summarizes: clearing old tool results alone would leave the fresh
  # session just under the window and soon past it again.
  @claude_code_window 80_000

  @doc "The run options that size the context Alloy compacts to, for this provider."
  @spec window({module(), map()}) :: keyword()
  def window({AlloyClaudeCode, _config}),
    do: [max_tokens: @claude_code_window, compaction: %{clear_tool_results: false}]

  def window(_provider), do: []

  @doc "The provider session a run ended in, nil when it has none."
  @spec session(map()) :: map() | nil
  def session(%{metadata: %{provider_state: %{session_id: "" <> _} = state}}), do: state
  def session(_ran), do: nil

  @doc "Forgets every agent of a work that is done."
  @spec forget(String.t()) :: :ok
  def forget(id),
    do:
      Agent.update(
        Workflow.Project.via(__MODULE__),
        &Map.reject(&1, fn {{work, _actor}, _said} -> work == id end)
      )

  @doc "What is said to a step's agent this turn: its note, the static review section when it decides, and its own text on a first message, and where it is."
  @spec message(Workflow.step(), map(), list(), map()) :: String.t()
  def message(step, work, said, snapshot \\ %{}) do
    # The work's own text, once: after that the agent has it.
    [
      step.note,
      owner(work),
      review(step, work, snapshot),
      said == [] && text(work),
      said == [] && own(work),
      said == [] && pinned(work),
      project(work)
    ]
    |> Enum.filter(&is_binary/1)
    |> Enum.join("\n\n")
  end

  # A reviewer is held to its decision, so only a reviewer gets the static review section.
  defp review(%{agent: %{decides: true}}, work, %{} = snapshot) when map_size(snapshot) > 0 do
    case StaticReview.section(work, snapshot) do
      "" -> nil
      section -> section
    end
  end

  defp review(_step, _work, _snapshot), do: nil

  # What the owner said to the work since its last turn, whichever agent this is.
  defp owner(%{"id" => id, "root" => root}) do
    case Checkout.heard(root, id) do
      [] -> nil
      said -> Enum.join(["From the work's owner:" | said], "\n\n")
    end
  end

  defp owner(_work), do: nil

  # Seen live: a story in the story's shape (title, story, rules) has no text, so its
  # agents were shown its criteria alone, went to the story files for the story, and
  # built or judged a neighbouring one's. Its own title and story are said here.
  defp text(%{"text" => "" <> text}), do: text

  defp text(work) do
    case Enum.filter([work["title"], work["story"]], &(is_binary(&1) and &1 != "")) do
      [] -> nil
      said -> Enum.join(said, "\n\n")
    end
  end

  # A story's or journey's own parts, so no agent goes to the story files for them.
  defp own(work) do
    # A story's criteria name their rule's and scenario's ids, so a test can name them.
    case work["stages"] || Workflow.StoryFile.labelled(work) do
      [_ | _] = parts ->
        word = if work["stages"], do: "stages", else: "criteria"

        story =
          case work["story_id"] do
            "" <> id when id != "" -> " (story #{id})"
            _none -> ""
          end

        lines = parts |> Enum.with_index(1) |> Enum.map(fn {part, n} -> "#{n}. #{part}" end)
        Enum.join(["This work's own #{word}#{story}, and no other story's:" | lines], "\n")

      _none ->
        nil
    end
  end

  # A story handed in at a commit is read at that commit, never on the branch,
  # which may have moved on since; one queued at a newer commit builds the difference.
  defp pinned(%{"story_at" => "" <> sha, "story_path" => "" <> path} = work) do
    at =
      "This story is as it is at commit #{sha}: read it with `git show #{sha}:#{path}`, " <>
        "never from the branch, which may have moved on."

    case work do
      %{"story_from" => "" <> from} ->
        at <>
          "\n\nYou build the difference between #{from} and #{sha}: the work at #{from} " <>
          "builds the story as it was there. `git diff #{from}..#{sha} -- #{path}` says:\n\n" <>
          (work["story_diff"] || "")

      _first ->
        at
    end
  end

  defp pinned(_work), do: nil

  # Said only of a work inside another project's checkout: there a `cd` is lost
  # between an agent's commands. How to run a tool there is the plugin's to say.
  defp project(%{"project" => "" <> project}),
    do:
      "The work is in the `#{project}` directory of this checkout. A `cd` does not carry " <>
        "between commands."

  defp project(_work), do: nil

  # A reviewer answers through this, so nothing is read out of its prose.
  @doc "The `decide` tool of an agent that decides, kept in `decided`; none for one that does not."
  @spec decide(map(), pid()) :: list()
  def decide(%{decides: decides} = agent, decided) when decides in [true, :may] do
    [
      Alloy.Tool.inline(
        name: "decide",
        description:
          agent[:decision] || "Record your review: pass, or fail with a note on what must change.",
        input_schema: %{
          type: "object",
          properties: %{
            decision: %{type: "string", enum: ["pass", "fail"]},
            note: %{type: "string"},
            gaps: %{
              type: "array",
              items: %{type: "string"},
              description:
                "With a pass: each thing you were asked to check and did not or could not, " <>
                  "and each thing you found unmet and let pass, one line each, saying what " <>
                  "and why. Leave it out when there is none. Someone closes each one after " <>
                  "the work lands, so never pass over one in silence."
            }
          },
          required: ["decision"]
        },
        execute: fn input, _context ->
          said = %{"status" => input["decision"], "note" => input["note"]}

          said =
            case Enum.filter(List.wrap(input["gaps"]), &(is_binary(&1) and &1 != "")) do
              [] -> said
              gaps -> Map.put(said, "gaps", gaps)
            end

          Agent.update(decided, fn _ -> said end)
          {:ok, "Recorded."}
        end
      )
    ]
  end

  def decide(_agent, _decided), do: []

  # The product manager's questions go to the person as a round on the work's
  # page; the work then waits on its `answers` event (`Workflow.Interview`).
  defp ask(%{asks: true} = agent, %{"id" => id, "root" => root}) do
    [
      ask_tool(fn questions ->
        with :ok <- Workflow.Interview.room(root, id, agent[:rounds]),
             {:ok, %{"round" => _n} = reply} <-
               Workflow.Server.call("ask", %{"work" => id, "questions" => questions}) do
          Workflow.Interview.asked(root, id, reply, questions)

          {:ok,
           "Round #{reply["round"]} is with the person at #{reply["url"]}. End your turn now."}
        else
          {:error, "" <> why} -> {:error, why}
          refused -> {:error, "The round was not taken: #{inspect(refused)}"}
        end
      end)
    ]
  end

  defp ask(_agent, _work), do: []

  @doc "The `ask` tool: one round of questions, handed to `send`, which answers what the agent is told."
  @spec ask_tool(([map()] -> {:ok, String.t()} | {:error, String.t()})) :: Alloy.Tool.Inline.t()
  def ask_tool(send) do
    Alloy.Tool.inline(
      name: "ask",
      description:
        "Ask the person one round of questions, answered on the work's page. End your " <>
          "turn after it: the answers come back in your next message.",
      input_schema: %{
        type: "object",
        properties: %{
          questions: %{
            type: "array",
            minItems: 1,
            items: %{
              type: "object",
              properties: %{
                title: %{type: "string"},
                body: %{type: "string"},
                recommended: %{type: "string", description: "The answer a \"yes\" accepts"},
                guide: %{
                  type: "string",
                  description:
                    "For the chat that puts this to the person, never shown to them: what " <>
                      "the answer has to settle, and what you do if they do not mind."
                },
                options: %{
                  type: "array",
                  items: %{type: "string"},
                  minItems: 2,
                  maxItems: 4,
                  description:
                    "The choices the person picks from, the recommended one first. " <>
                      "They can always write their own instead."
                }
              },
              required: ["title", "body", "recommended"]
            }
          }
        },
        required: ["questions"]
      },
      execute: fn %{"questions" => questions}, _context -> send.(questions) end
    )
  end

  defp outcome({:ok, result}), do: "#{result.status}, #{result.turns} turns"
  defp outcome({:error, result}), do: "failed: #{inspect(result.error)}"

  # What an agent is doing, as it does it: a line per tool call.
  defp watch(id, step, %{event: :tool_start, payload: %{name: name, input: input}}) do
    said = input |> inspect(limit: 6) |> String.slice(0, 160)
    Logger.info("[Workflow #{id}] #{step.name} #{name} #{said}")
  end

  defp watch(_id, _step, _event), do: :ok

  @doc "Appends one of Alloy's events, its payload in full, to a conversation's file."
  @spec keep(String.t() | nil, map(), term()) :: :ok
  def keep(conversation, who, %{event: event, payload: payload}),
    do: Workflow.Conversation.append(conversation, who, event, payload)

  def keep(conversation, who, event),
    do: Workflow.Conversation.append(conversation, who, :event, event)
end
