defmodule Workflow.Eval do
  @moduledoc """
  One measured interview: the product manager, on its own brief and tools as the
  loop runs it, against a scripted person, in a throwaway copy of a project.
  Nothing is asserted: a run writes what happened (`mix workflow.eval`).

  A scenario is a folder:

    * `request.md`: what the person asked for, as the interview is handed it
    * `person.md`: what the person knows and wants, which the scripted person answers from
    * `expect.md`: what the written files should say, one per line (optional)
    * `repo/`: the project the interview runs in, or `source`: a commit of the
      repository the scenario is in, which is exported whole

  With `chat:` (the chat's own instructions, a file), a chat agent stands between
  the two as it does for a real person: it is given each round as
  `wait_for_questions` gives it, talks to the person, and sends the answers.
  Without it the person answers the round as the work's page takes it.

  The rounds reach the product manager in the loop's own words
  (`Workflow.Interview.status/2`), and its `ask` tool is the loop's, so a change
  to either is measured here.
  """

  alias Workflow.Agents
  alias Workflow.Interview

  # The product manager's own model.
  @model "claude-opus-5-5"
  # A round past this is a run that never ends, not a measurement.
  @most_rounds 12

  @person """
  You play a person who asked a product team to build something. A product manager
  is interviewing you. Below is everything you know and want. Answer each question
  as this person would: short, plain, in their voice.

  - Where a question's recommended answer is what you want, say yes.
  - Where what you know settles it differently, say what you want instead.
  - Where what you know does not say and this person would not care, say it is the
    product manager's call. Never invent a requirement that is not below.
  - Answer every question, in order, with the `answer` tool.
  """

  @person_live """
  You play a person who asked a product team to build something. You are in a chat
  with an assistant that puts the team's questions to you. Below is everything you
  know and want. Reply as this person would in a chat: short, plain, in their voice,
  in plain text only.

  - Where a recommended answer is what you want, say yes.
  - Where what you know settles it differently, say what you want instead.
  - Where what you know does not say and this person would not care, say it is the
    team's call. Never invent a requirement that is not below.
  """

  @chat """


  In this conversation `say` is how you speak to the person: it puts your words to
  them and answers with what they say back. You have no question tool here, so ask
  in plain words with `say`. `answer_questions` is as described above. A round has
  just come back from `wait_for_questions`; it is your next message. Put it to the
  person and send their answers.
  """

  @judge """
  You judge an interview a product manager ran with a person, and change nothing.
  You are in the project's checkout as the interview left it. The project as it was
  before the interview is the git tag `fixture` (`git show fixture:<path>`,
  `git diff fixture`).

  Sort every question into exactly one class:

  - `person`: only the person could answer it. It changes what they or their users
    can do, what happens to them, or what they pay, and nothing the product manager
    had settles it.
  - `agent`: the product manager could have decided it itself and noted the call:
    wording, layout, empty and error states, who may do what by the project's own
    convention, anything about how it is built, and what kind of thing the request
    is (a story, a journey, an issue).
  - `repeat`: the person had already answered it, in the request or an earlier round.
  - `files`: the answer was in the project at `fixture`: its notes, personas,
    journeys, stories or code. Find the file before you say so.

  Then, for each expectation, say whether the files the interview wrote meet it.
  Read the files. Answer once, with the `verdict` tool.
  """

  @doc "Runs the scenario in `dir` once and answers what happened, as the artifact's map."
  @spec run(String.t(), keyword()) :: map()
  def run(dir, opts \\ []) do
    dir = Path.expand(dir)
    model = opts[:model] || @model
    request = File.read!(Path.join(dir, "request.md"))
    person = File.read!(Path.join(dir, "person.md"))
    root = fixture(dir)
    step = step(opts[:workflow] || "interview")
    system = Agents.system(step.agent)
    began = System.monotonic_time(:second)

    state =
      turn(%{
        root: root,
        step: step,
        system: system,
        request: request,
        person: person,
        provider: provider(model, root),
        person_provider: provider(opts[:person_model] || "claude-sonnet-5-5", scratch()),
        chat: opts[:chat] && File.read!(Path.expand(opts[:chat])),
        chat_provider: provider(opts[:chat_model] || "claude-sonnet-5-5", scratch()),
        rounds: [],
        said: [],
        session: nil,
        calls: [],
        turns: 0,
        stalls: 0,
        ended: nil
      })

    seconds = System.monotonic_time(:second) - began
    expectations = expectations(dir)
    verdict = judge(state, expectations, provider(opts[:judge_model] || model, root))
    rounds = classed(state.rounds, verdict["questions"] || [])
    classes = for round <- rounds, q <- round["questions"], do: q["class"] || "unjudged"

    %{
      "scenario" => Path.basename(dir),
      "at" => DateTime.utc_now() |> DateTime.to_iso8601(),
      "loop" => git(File.cwd!(), ["rev-parse", "--short", "HEAD"]),
      "model" => model,
      "workflow" => opts[:workflow] || "interview",
      "chat" => opts[:chat],
      "system" => system,
      "ended" => state.ended,
      "rounds" => rounds,
      "written" => written(root),
      "refused" => refused(root),
      "expectations" => verdict["expectations"] || [],
      "calls" => Enum.reverse(state.calls),
      "metrics" => %{
        "rounds" => length(rounds),
        "questions" => length(classes),
        "per_round" => Enum.map(rounds, &length(&1["questions"])),
        # What the chat said to the person, a round: the person's time, as rounds are.
        "said_per_round" => Enum.map(rounds, &length(&1["talk"] || [])),
        "classes" => Enum.frequencies(classes),
        "turns" => state.turns,
        "seconds" => seconds
      },
      "checkout" => root
    }
  end

  @doc "One line a person reads: how the run ended, its rounds and who could have answered what."
  @spec summary(map()) :: String.t()
  def summary(%{"metrics" => m} = run) do
    met = Enum.count(run["expectations"], & &1["met"])

    "#{run["scenario"]}: #{run["ended"]}, #{m["rounds"]} rounds, #{m["questions"]} questions " <>
      "#{inspect(m["per_round"])}, #{inspect(m["classes"])}, expectations #{met}/" <>
      "#{length(run["expectations"])}, #{m["seconds"]}s"
  end

  # The product manager's turns, each followed by the person's answers, until it
  # passes, stops asking, or will not stop.
  defp turn(%{ended: nil} = state) do
    snapshot = %{head: "h", main: "main", commits: 0, results: %{"rounds" => state.rounds}}
    %{note: note} = Interview.status(state.step, snapshot)
    prompt = if state.said == [], do: note <> "\n\n" <> state.request, else: note

    {:ok, decided} = Agent.start_link(fn -> %{} end)
    {:ok, asked} = Agent.start_link(fn -> nil end)
    {:ok, calls} = Agent.start_link(fn -> [] end)
    n = state.turns + 1

    ask =
      Agents.ask_tool(fn questions ->
        limit = state.step.agent[:rounds]

        Agent.get_and_update(asked, fn
          nil when is_integer(limit) and length(state.rounds) >= limit ->
            {{:error, "All #{limit} rounds are asked, and no more go to the person."}, nil}

          nil ->
            {{:ok, "Round #{length(state.rounds) + 1} is with the person. End your turn now."},
             questions}

          open ->
            {{:error, "The round was not taken: a round is already open."}, open}
        end)
      end)

    result =
      Alloy.run(
        prompt,
        [
          messages: state.said,
          context: %{bash_env: %{}},
          provider: Agents.resume(state.provider, state.session),
          tools:
            Agents.tools(state.step.agent) ++ Agents.decide(state.step.agent, decided) ++ [ask],
          working_directory: state.root,
          system_prompt: state.system,
          max_retries: 0,
          max_turns: 200,
          on_event: fn
            %{event: :tool_start, payload: %{name: name, input: input}} ->
              call = %{"turn" => n, "name" => name, "input" => brief(input)}
              Agent.update(calls, &[call | &1])

            _other ->
              :ok
          end
        ] ++ Agents.window(state.provider)
      )

    questions = Agent.get(asked, & &1)
    decision = Agent.get(decided, & &1)
    made = Agent.get(calls, & &1)
    Enum.each([decided, asked, calls], &Agent.stop/1)

    state = %{state | turns: n, calls: made ++ state.calls}

    state =
      case result do
        {_status, %{messages: messages} = ran} ->
          %{state | said: messages, session: Agents.session(ran)}

        _none ->
          state
      end

    cond do
      match?({:error, _}, result) ->
        {:error, failed} = result
        %{state | ended: "errored: #{inspect(failed[:error] || failed, limit: 20)}"}

      questions ->
        round = %{"round" => length(state.rounds) + 1, "questions" => questions}
        {answers, talk} = answers(state, round)
        round = round |> Map.put("answers", answers) |> Map.put("talk", talk)
        rounds = state.rounds ++ [round]
        ended = if length(rounds) >= @most_rounds, do: "stopped at #{@most_rounds} rounds"
        turn(%{state | rounds: rounds, stalls: 0, ended: ended})

      decision["status"] == "pass" ->
        %{state | ended: "passed"}

      state.stalls >= 1 ->
        %{state | ended: "stalled: two turns with no round and no pass"}

      true ->
        turn(%{state | stalls: state.stalls + 1})
    end
  end

  defp turn(state), do: state

  # A round's answers, in the shape the server sends them, and what was said to get them.
  defp answers(%{chat: nil} = state, round), do: {scripted(state, round), []}

  # Through a chat agent, on the chat's own instructions.
  defp answers(state, round) do
    {:ok, kept} = Agent.start_link(fn -> %{answers: nil, talk: [], said: [], session: nil} end)
    titles = Enum.map(round["questions"], & &1["title"])
    {_module, person_config} = state.person_provider

    earlier =
      for r <- state.rounds, {q, i} <- Enum.with_index(r["questions"]) do
        "#{q["title"]}\nYou answered: #{Enum.at(r["answers"], i)["answer"]}"
      end

    say =
      Alloy.Tool.inline(
        name: "say",
        description: "Says your words to the person, and answers with what they say back.",
        input_schema: %{
          type: "object",
          properties: %{text: %{type: "string"}},
          required: ["text"]
        },
        execute: fn %{"text" => text}, _context ->
          %{said: said, session: session} = Agent.get(kept, & &1)

          # The person is told once what they asked for and have answered so far.
          heard =
            if said == [] do
              Enum.join(
                Enum.filter(
                  [
                    "What you asked the team for:\n\n#{state.request}",
                    if(earlier != [],
                      do: "What you have answered so far:\n\n" <> Enum.join(earlier, "\n\n")
                    ),
                    "The assistant says:\n\n#{text}"
                  ],
                  & &1
                ),
                "\n\n"
              )
            else
              text
            end

          result =
            Alloy.run(heard,
              messages: said,
              provider: Agents.resume(state.person_provider, session),
              tools: [],
              working_directory: person_config.workdir,
              system_prompt: @person_live <> "\n" <> state.person,
              max_retries: 0,
              max_turns: 2
            )

          case result do
            {:ok, %{text: "" <> reply, messages: messages} = ran} ->
              Agent.update(kept, fn k ->
                %{
                  k
                  | said: messages,
                    session: Agents.session(ran),
                    talk: k.talk ++ [%{"chat" => text, "person" => reply}]
                }
              end)

              {:ok, reply}

            other ->
              {:error, "The person did not reply: #{inspect(other, limit: 10)}"}
          end
        end
      )

    send =
      Alloy.Tool.inline(
        name: "answer_questions",
        description:
          "Sends the person's answers to the round: one answer for every question, by its " <>
            "title. An answer is the person's own words, as they said them. Where their words " <>
            "need it, add reading: one line on what you take them to settle.",
        input_schema: %{
          type: "object",
          properties: %{
            answers: %{
              type: "array",
              items: %{
                type: "object",
                properties: %{
                  title: %{type: "string"},
                  answer: %{type: "string"},
                  reading: %{type: "string"}
                },
                required: ["title", "answer"]
              }
            }
          },
          required: ["answers"]
        },
        execute: fn %{"answers" => answers}, _context ->
          # Seen: a model sends the list as a JSON string.
          answers =
            with "" <> json <- answers, {:ok, [_ | _] = list} <- Jason.decode(json) do
              list
            else
              _other -> answers
            end

          given = if is_list(answers), do: Map.new(answers, &{&1["title"], &1}), else: %{}

          case Enum.find(titles, &(String.trim(to_string(given[&1]["answer"])) == "")) do
            nil ->
              ordered = Enum.map(titles, &Map.take(given[&1], ["title", "answer", "reading"]))
              Agent.update(kept, &%{&1 | answers: ordered})
              {:ok, "Round #{round["round"]} is answered; the team has the answers."}

            missing ->
              {:error, "Question \"#{missing}\" of round #{round["round"]} has no answer."}
          end
        end
      )

    asked = %{
      work: "interview",
      round: round["round"],
      questions:
        Enum.map(round["questions"], &Map.take(&1, ~w(title body recommended options guide)))
    }

    {module, config} = state.chat_provider

    Alloy.run(Jason.encode!(asked, pretty: true),
      provider: {module, config},
      tools: [say, send],
      until_tool: "answer_questions",
      working_directory: config.workdir,
      system_prompt: state.chat <> @chat,
      max_retries: 0,
      max_turns: 40
    )

    %{answers: answers, talk: talk} = Agent.get(kept, & &1)
    Agent.stop(kept)

    {answers || Enum.map(titles, &%{"title" => &1, "answer" => "(no answer)"}), talk}
  end

  # The scripted person's own answers to a round, as the work's page takes them.
  defp scripted(state, round) do
    {:ok, said} = Agent.start_link(fn -> nil end)

    earlier =
      for r <- state.rounds, {q, i} <- Enum.with_index(r["questions"]) do
        "#{q["title"]}\nYou answered: #{Enum.at(r["answers"], i)["answer"]}"
      end

    asked =
      round["questions"]
      |> Enum.with_index(1)
      |> Enum.map(fn {q, i} ->
        options = if q["options"], do: "\nOptions: #{Enum.join(q["options"], " | ")}", else: ""
        "#{i}. #{q["title"]}\n#{q["body"]}\nRecommended: #{q["recommended"]}#{options}"
      end)

    prompt =
      Enum.join(
        [
          "What you asked for:\n\n#{state.request}",
          if(earlier != [],
            do: "What you have answered so far:\n\n" <> Enum.join(earlier, "\n\n")
          ),
          "Round #{round["round"]}, #{length(asked)} questions:\n\n" <> Enum.join(asked, "\n\n")
        ]
        |> Enum.filter(& &1),
        "\n\n"
      )

    answer =
      Alloy.Tool.inline(
        name: "answer",
        description: "Your answers to the round, one per question, in order.",
        input_schema: %{
          type: "object",
          properties: %{answers: %{type: "array", items: %{type: "string"}}},
          required: ["answers"]
        },
        execute: fn %{"answers" => answers}, _context ->
          # Seen on the first run: the list came as its JSON text.
          answers = with "" <> text <- answers, {:ok, list} <- Jason.decode(text), do: list

          if is_list(answers) and length(answers) == length(asked) do
            Agent.update(said, fn _ -> answers end)
            {:ok, "Sent."}
          else
            {:error,
             "#{length(asked)} questions were asked: answer each, as a list of #{length(asked)}."}
          end
        end
      )

    {scratch_module, scratch_config} = state.person_provider

    Alloy.run(prompt,
      provider: {scratch_module, scratch_config},
      tools: [answer],
      until_tool: "answer",
      working_directory: scratch_config.workdir,
      system_prompt: @person <> "\n" <> state.person,
      max_retries: 0,
      max_turns: 6
    )

    given = Agent.get(said, & &1) || List.duplicate("(no answer)", length(asked))
    Agent.stop(said)

    round["questions"]
    |> Enum.zip(given)
    |> Enum.map(fn {q, a} -> %{"title" => q["title"], "answer" => a} end)
  end

  # Who could have answered each question, and whether the files say what was wanted.
  defp judge(%{rounds: []}, [], _provider), do: %{}

  defp judge(state, expectations, {_module, config} = provider) do
    {:ok, kept} = Agent.start_link(fn -> %{} end)

    questions =
      for round <- state.rounds, {q, i} <- Enum.with_index(round["questions"], 1) do
        "#{round["round"]}.#{i} #{q["title"]}\n#{q["body"]}\nRecommended: #{q["recommended"]}\n" <>
          "Answered: #{Enum.at(round["answers"], i - 1)["answer"]}"
      end

    expected = expectations |> Enum.with_index(1) |> Enum.map(fn {e, i} -> "#{i}. #{e}" end)

    prompt =
      Enum.join(
        [
          "What the person asked for:\n\n#{state.request}",
          "What the person knew and wanted (the product manager did not see this):\n\n#{state.person}",
          "The questions, by round:\n\n" <> Enum.join(questions, "\n\n"),
          "The expectations:\n\n" <> Enum.join(expected, "\n")
        ],
        "\n\n"
      )

    verdict =
      Alloy.Tool.inline(
        name: "verdict",
        description:
          "Your verdict: a class for every question and a finding for every expectation.",
        input_schema: %{
          type: "object",
          properties: %{
            questions: %{
              type: "array",
              items: %{
                type: "object",
                properties: %{
                  id: %{type: "string", description: "Round and position, as given: 2.3"},
                  class: %{type: "string", enum: ["person", "agent", "repeat", "files"]},
                  why: %{type: "string"}
                },
                required: ["id", "class", "why"]
              }
            },
            expectations: %{
              type: "array",
              items: %{
                type: "object",
                properties: %{
                  n: %{type: "integer"},
                  met: %{type: "boolean"},
                  why: %{type: "string"}
                },
                required: ["n", "met", "why"]
              }
            }
          },
          required: ["questions", "expectations"]
        },
        execute: fn input, _context ->
          Agent.update(kept, fn _ -> input end)
          {:ok, "Recorded."}
        end
      )

    Alloy.run(
      prompt,
      [
        provider: provider,
        tools: [Alloy.Tool.Core.Read, Alloy.Tool.Core.Bash, verdict],
        until_tool: "verdict",
        context: %{bash_env: %{}},
        working_directory: config.workdir,
        system_prompt: @judge,
        max_retries: 0,
        max_turns: 80
      ] ++ Agents.window(provider)
    )

    found = Agent.get(kept, & &1)
    Agent.stop(kept)

    Map.update(found, "expectations", [], fn list ->
      Enum.map(list, &Map.put(&1, "expectation", Enum.at(expectations, &1["n"] - 1)))
    end)
  end

  defp classed(rounds, judged) do
    by_id = Map.new(judged, &{&1["id"], &1})

    for round <- rounds do
      questions =
        for {q, i} <- Enum.with_index(round["questions"], 1) do
          found = by_id["#{round["round"]}.#{i}"] || %{}
          answered = Enum.at(round["answers"], i - 1)

          q
          |> Map.put("answer", answered["answer"])
          |> Map.merge(Map.take(answered, ["reading"]))
          |> Map.merge(Map.take(found, ["class", "why"]))
        end

      %{"round" => round["round"], "questions" => questions, "talk" => round["talk"] || []}
    end
  end

  defp step(name) do
    # A path to a workflow file measures that file: an older brief, or one being tried.
    file =
      if String.ends_with?(name, ".json"),
        do: Path.expand(name),
        else: Path.join(Workflow.Workflows.dir(), name <> ".json")

    {:ok, %{steps: steps}} = Workflow.Workflows.load_file(file)

    Enum.find(steps, &is_map_key(&1, :agent))
  end

  defp provider(model, workdir),
    do: {AlloyClaudeCode, %{model: model, workdir: workdir, env: [{"DISABLE_AUTO_COMPACT", "1"}]}}

  defp expectations(dir) do
    case File.read(Path.join(dir, "expect.md")) do
      {:ok, text} ->
        text
        |> String.split("\n", trim: true)
        |> Enum.map(&String.trim_leading(&1, "- "))
        |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))

      {:error, _none} ->
        []
    end
  end

  @doc "The scenario's project, in a folder of its own, committed and tagged `fixture`."
  @spec fixture(String.t()) :: String.t()
  def fixture(dir) do
    root = scratch()

    case File.read(Path.join(dir, "source")) do
      {:ok, sha} ->
        top = git(dir, ["rev-parse", "--show-toplevel"])

        {_, 0} =
          System.cmd("sh", [
            "-c",
            ~s(git -C "$1" archive "$2" | tar -x -C "$3"),
            "sh",
            top,
            String.trim(sha),
            root
          ])

      {:error, _none} ->
        File.cp_r!(Path.join(dir, "repo"), root)
    end

    git(root, ["init", "-q", "-b", "main"])
    git(root, ["config", "user.name", "Product Manager"])
    git(root, ["config", "user.email", "product@example.com"])
    git(root, ["add", "-A"])
    git(root, ["commit", "-q", "-m", "The project as the interview finds it"])
    git(root, ["tag", "fixture"])
    root
  end

  defp scratch do
    path =
      Path.join(
        System.tmp_dir!(),
        "workflow-eval-#{System.unique_integer([:positive])}-#{System.os_time(:second)}"
      )

    File.mkdir_p!(path)
    path
  end

  # What the interview left: committed, and not (which a real one would lose).
  defp written(root) do
    committed =
      root |> git(["diff", "--name-only", "fixture", "HEAD"]) |> String.split("\n", trim: true)

    loose = root |> git(["status", "--porcelain"]) |> String.split("\n", trim: true)
    %{"committed" => committed, "uncommitted" => loose}
  end

  defp refused(root) do
    for path <- Path.wildcard(Path.join(root, ".code_my_spec/stories/*.yml")),
        "" <> why <- [Workflow.Write.refused(File.read!(path))],
        do: "#{Path.relative_to(path, root)}: #{why}"
  end

  defp git(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(out)
  end

  # A call's arguments, short enough to read down a page.
  defp brief(input) when is_map(input) do
    Map.new(input, fn
      {key, "" <> value} when byte_size(value) > 400 -> {key, String.slice(value, 0, 400) <> "…"}
      pair -> pair
    end)
  end

  defp brief(input), do: input
end
