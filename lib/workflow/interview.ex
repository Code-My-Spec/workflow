defmodule Workflow.Interview do
  @moduledoc """
  An interview, and the project's personas: the product manager asks the person
  rounds of questions (`interview`), each answered on the work's page while the
  work waits on its `answers` event (`answers`), until it writes the story,
  journey or persona files and passes. The system then merges them into the
  main copy (`promote`), and what it wrote is queued for what it is ready for
  (`queue`): a stub to be specified, a specified story or journey to be built.
  An interview is intake and writes stubs; a `specify` work is the
  specification conversation for one of them.

  The rounds are kept with the work's results under no tree (`"rounds"`): each
  its number, its questions and, once the person sent them, its answers. The
  loop reads none of it but whether the last round is answered.
  """

  @behaviour Workflow.Template

  alias Workflow.Checkout
  alias Workflow.Parts

  @files ~r{(^|/)\.code_my_spec/(stories|journeys)/([^/]+)\.yml$}

  @impl true
  def steps, do: Workflow.Workflows.steps!("interview")

  @impl true
  def status(%{name: "interview"} = step, snapshot) do
    rounds = rounds(snapshot)

    cond do
      open(rounds) -> :done
      # An agent that only asks (a page design's): done once its round is asked.
      not is_map_key(step[:agent] || %{}, :decides) and rounds != [] -> :done
      rejected = get_in(snapshot, [:results, "rejected"]) -> %{note: rejected(rejected)}
      Parts.found(snapshot, "interview")["status"] == "pass" -> :done
      true -> %{note: note(rounds, get_in(step, [:agent, :rounds]))}
    end
  end

  # The work itself, once the round is answered, where a kind keeps it apart
  # from the asking. Seen live: main was merged in after a rejection, and the
  # designer, asked afresh at the new tree, never saw it: kept under no tree, it
  # is owed first.
  def status(%{name: "design"}, snapshot) do
    cond do
      rejected = get_in(snapshot, [:results, "rejected"]) ->
        %{note: rejected(rejected)}

      # A work begun before the step had a name of its own passed as `interview`.
      passed?(snapshot, "design") or passed?(snapshot, "interview") ->
        :done

      true ->
        %{
          note:
            answers(rounds(snapshot)) <>
              "\n\nDo the work, commit it, and call `decide` with pass."
        }
    end
  end

  # An open round blocks the work whatever the product manager decided.
  def status(%{name: "answers"}, snapshot) do
    case open(rounds(snapshot)) do
      nil ->
        :done

      round ->
        %{note: "Waiting on the person's answers to round #{round["round"]}: #{round["url"]}"}
    end
  end

  def status(%{name: "promote"}, snapshot) do
    case Parts.found(snapshot, "promote") do
      %{"status" => "promoted"} -> :done
      %{"status" => "refused", "note" => note} -> {:to, "interview", %{note: note}}
      %{"status" => "conflicted", "note" => note} -> {:to, "interview", %{note: note, stop: true}}
      nil -> %{}
    end
  end

  @impl true
  def perform("promote", %{"root" => root, "id" => id}, snapshot) do
    written = written(root, snapshot[:main])

    case Enum.find_value(written, &refused(root, &1)) || left_behind(root, snapshot[:main]) do
      nil when snapshot.commits > 0 ->
        # The product manager's own work: it is the one that writes story files.
        root
        |> Checkout.promote(snapshot, id, [], true)
        |> Map.put("written", moved(root, snapshot[:main], written))

      # An ask (`Workflow.Messages`) may have nothing of the product manager's to
      # do, or only a queue change: it ends there. Seen in the auction drill
      # (2026-12-07): one committed a notes file only to get out.
      nil when binary_part(id, 0, min(byte_size(id), 4)) == "ask-" ->
        %{"status" => "promoted", "note" => "Nothing was committed, so nothing was landed."}

      nil ->
        refused("Nothing is committed. Write the files, commit them with git, and pass again.")

      why ->
        refused(why)
    end
  end

  @doc """
  Hands in what each story and journey among `written` is ready for, at the
  back of the server's queue: a stub (a story with no rules or with a question
  open, a journey with a stage that has no `done_when`) its specification
  conversation, as
  `spec-<id>`; a specified one its build, by its id. Nobody grooms. Called
  once the work has ended. Seen live: handed in from a step of the interview,
  a story of the interview's own id was refused as unfinished, and the step
  said queued.
  """
  def queue(work, written) do
    queued =
      for path <- written,
          [_, _, folder, id] = Regex.run(@files, path) do
        kind = if folder == "stories", do: "story", else: "journey"

        case gone_or_ready(kind, File.read(Path.join(work["repo"] || work["root"] || "", path))) do
          :gone ->
            "#{kind} #{id}: not queued, its file is gone"

          :stub ->
            "#{kind} #{id}: to be specified, #{inspect(Workflow.Works.hand_in(specify(kind, id, path)))}"

          # Seen live: four stories with no enforced scenario were queued, and each
          # stopped at its first step for having no criteria.
          :unbuilt ->
            "story #{id}: not queued, no scenario is enforced"

          :build ->
            "#{kind} #{id}: #{inspect(Workflow.Works.hand_in(%{"kind" => kind, "id" => id}))}"
        end
      end

    Workflow.Run.next_in_slot()
    Enum.join(queued, ", ")
  end

  @doc """
  What a story or journey file is ready for, read from the file alone:
  `:stub` (to be specified), `:build`, or `:unbuilt` for a specified story
  with no scenario enforced. A file that cannot be read is taken as it was
  before stubs: `:build`.
  """
  @spec ready(String.t(), {:ok, String.t()} | {:error, term()}) :: :stub | :build | :unbuilt
  def ready("story", {:ok, yml}) do
    story = Workflow.StoryFile.read(yml)

    cond do
      story["rules"] in [nil, [], ""] -> :stub
      # A change asked of a specified story waits in its `questions`.
      story["questions"] not in [nil, [], "", "[]"] -> :stub
      Workflow.StoryFile.criteria(story) in [nil, []] -> :unbuilt
      true -> :build
    end
  end

  def ready("journey", {:ok, yml}) do
    stages = yml |> String.split(~r/^stages:/m, parts: 2) |> Enum.at(1, "")
    count = length(Regex.scan(~r/^\s+(- )?name:/m, stages))
    done = length(Regex.scan(~r/^\s+(- )?done_when: *["']?[^\s"']/m, stages))
    asked = yml =~ ~r/^questions:[ \t]*\n\s+- /m
    if count == 0 or done < count or asked, do: :stub, else: :build
  end

  def ready(_kind, _unread), do: :build

  defp gone_or_ready(_kind, {:error, :enoent}), do: :gone
  defp gone_or_ready(kind, read), do: ready(kind, read)

  defp specify(kind, id, path),
    do: %{
      "kind" => "specify",
      "id" => "spec-#{id}",
      "text" => "Specify the #{kind} `#{path}` with the person."
    }

  @doc "The round `questions` were asked as, kept with the work's results."
  @spec asked(String.t(), String.t(), map(), list()) :: :ok
  def asked(root, id, %{"round" => n} = reply, questions) do
    round = %{"round" => n, "url" => reply["url"], "questions" => questions}
    Checkout.update(root, id, &Map.update(&1, "rounds", [round], fn had -> had ++ [round] end))
    :ok
  end

  @doc "The person's answers (an `answers` event), kept on the round they answer."
  @spec answered(String.t(), String.t(), map()) :: :ok
  def answered(root, id, %{"round" => n, "answers" => answers}) do
    Checkout.update(root, id, fn found ->
      Map.update(found, "rounds", [], fn rounds ->
        Enum.map(rounds, &if(&1["round"] == n, do: Map.put(&1, "answers", answers), else: &1))
      end)
    end)

    :ok
  end

  def answered(_root, _id, _payload), do: :ok

  defp rounds(snapshot), do: get_in(snapshot, [:results, "rounds"]) || []

  defp open(rounds) do
    case List.last(rounds) do
      %{"answers" => _} -> nil
      round -> round
    end
  end

  defp rejected(note),
    do:
      "The person rejected what you handed in. What they said:\n\n#{note}\n\n" <>
        "Change the work to answer that, commit it, and call `decide` with pass."

  defp answers(rounds) do
    said =
      for round <- rounds, {q, i} <- Enum.with_index(round["questions"], 1) do
        answered = Enum.at(round["answers"], i - 1)

        # What the chat took the person's words to settle, when it said: its, not theirs.
        reading =
          case answered["reading"] do
            "" <> reading when reading != "" -> "\nThe chat's reading: #{reading}"
            _none -> ""
          end

        "Round #{round["round"]}, #{i}. #{q["title"]}\n#{q["body"]}\n" <>
          "Answer: #{answered["answer"]}#{reading}"
      end

    "The person answered. Every round so far:\n\n" <> Enum.join(said, "\n\n")
  end

  # A step that names `rounds` asks no more than that many: the person's time is
  # the cost. One that names none (the design system's, the personas') asks as
  # many as its own brief walks.
  defp note([], _limit),
    do: "The person asked for this. Start on it, and send your first round with `ask`."

  defp note(rounds, limit) when is_integer(limit) and length(rounds) >= limit do
    answers(rounds) <>
      "\n\nThat was the last round. Decide whatever is still open yourself, write each " <>
      "call down, commit your files, and call `decide` with pass."
  end

  defp note(rounds, limit) when is_integer(limit) do
    answers(rounds) <>
      "\n\nCarry on from these answers. If they changed anything, or opened something " <>
      "you cannot settle yourself, send another round with `ask`. If they accepted it as " <>
      "it stands, commit your files and call `decide` with pass."
  end

  defp note(rounds, _none) do
    answers(rounds) <>
      "\n\nAsk the next round with `ask`, or, with nothing more to ask, write the file, " <>
      "commit it, and call `decide` with pass."
  end

  @doc "Whether the work may ask another round under its step's limit of `rounds`, if it names one."
  @spec room(String.t(), String.t(), pos_integer() | nil) :: :ok | {:error, String.t()}
  def room(root, id, limit) when is_integer(limit) do
    asked = length(Checkout.update(root, id, & &1)["rounds"] || [])

    if asked < limit,
      do: :ok,
      else:
        {:error,
         "All #{limit} rounds are asked, and no more go to the person. Decide what is still " <>
           "open yourself, write each call down, commit your files, and call `decide` with pass."}
  end

  def room(_root, _id, _none), do: :ok

  # The story and journey files the branch changes against the main copy's branch.
  defp written(root, main) when is_binary(main) do
    case Checkout.cmd("git", ["diff", "--name-only", "#{main}...HEAD"], [cd: root], &System.cmd/3) do
      {names, 0} -> names |> String.split("\n", trim: true) |> Enum.filter(&(&1 =~ @files))
      _unread -> []
    end
  end

  defp written(_root, _main), do: []

  # Of the files the branch changes, those to hand in when it lands (`queue/2`):
  # a file that is new, or that is ready for something else than it was on main.
  # Seen live (2026-12-08): a backlog cleanup deleted ten stories and marked
  # seventeen built, every one was handed in to be built, and the architect
  # planned twelve of them, one for a story that was gone.
  #
  # A file whose question was closed with nothing to build changed is not one:
  # seen live the same day, one interview opened a question on a built story,
  # the next took it back, and the story was handed in to be built again.
  @doc false
  def moved(root, main, written) do
    base =
      case Checkout.cmd("git", ["merge-base", main, "HEAD"], [cd: root], &System.cmd/3) do
        {sha, 0} -> String.trim(sha)
        _none -> main
      end

    for path <- written,
        [_, _, folder, _id] = Regex.run(@files, path),
        kind = if(folder == "stories", do: "story", else: "journey"),
        {:ok, now} <- [File.read(Path.join(root, path))],
        before <- [was(root, base, path)],
        before == nil or
          (ready(kind, {:ok, before}) != ready(kind, {:ok, now}) and
             not only_asked?(kind, before, now)),
        do: path
  end

  defp was(root, base, path) do
    case Checkout.cmd(
           "git",
           ["show", "#{base}:#{path}"],
           [cd: root, stderr_to_stdout: true],
           &System.cmd/3
         ) do
      {before, 0} -> before
      _absent -> nil
    end
  end

  # Whether the file is ready to build now and what is built from it (a story's
  # rules and scenarios, a journey's stages) is as it was: only a question went.
  defp only_asked?(kind, before, now),
    do: ready(kind, {:ok, now}) == :build and built_from(kind, before) == built_from(kind, now)

  defp built_from("story", yml) do
    story = Workflow.StoryFile.read(yml)
    {story["rules"], Workflow.StoryFile.criteria(story)}
  end

  defp built_from("journey", yml) do
    yml
    |> String.replace(~r/^questions:.*\n([ \t]+.*\n|\n)*/m, "")
    |> String.split(~r/^stages:/m, parts: 2)
    |> Enum.at(1, "")
    |> String.trim()
  end

  # A story file is checked again as it lands: `bash` writes past the write tool.
  defp refused(root, path) do
    with true <- path =~ ~r{/stories/},
         {:ok, content} <- File.read(Path.join(root, path)),
         "" <> why <- Workflow.Write.refused(content) do
      "#{path}: #{why}"
    else
      _fine -> nil
    end
  end

  defp refused(note), do: %{"status" => "refused", "note" => note}

  # Seen live (2026-12-07): a journey file was deleted while eight stories still
  # named it, main's own tests went red for three runs, and its plan was left an
  # orphan. Only what this branch removes is looked at (a rename is a removal),
  # so what a project already had dangling refuses nothing.
  defp left_behind(root, main) when is_binary(main) do
    git =
      &Checkout.cmd("git", &1, [cd: root, stderr_to_stdout: true], fn c, a, o ->
        System.cmd(c, a, o)
      end)

    with {names, 0} <-
           git.(["diff", "--no-renames", "--diff-filter=D", "--name-only", "#{main}...HEAD"]),
         {base, 0} <- git.(["merge-base", main, "HEAD"]) do
      names
      |> String.split("\n", trim: true)
      |> Enum.filter(&(&1 =~ @files))
      |> Enum.find_value(&left_by(root, &1, git, String.trim(base)))
    else
      _unread -> nil
    end
  end

  defp left_behind(_root, _main), do: nil

  defp left_by(root, path, git, base) do
    name = Path.basename(path, ".yml")
    home = path |> Path.dirname() |> Path.dirname()
    journey? = path =~ ~r{/journeys/}

    {folder, naming, says} =
      if journey?,
        do:
          {"stories", ~r/^journey:\s*["']?#{Regex.escape(name)}["']?\s*$/m,
           "still names it as its journey"},
        else:
          {"journeys", listed(removed_id(git, base, path) || name, name),
           "still lists it in a stage"}

    plan = Path.join([home, "plans", name <> ".json"])

    users =
      for file <- Path.wildcard(Path.join([root, home, folder, "*.yml"])),
          File.read!(file) =~ naming,
          do: Path.relative_to(file, root)

    cond do
      users != [] ->
        "#{path} is removed, but #{Enum.join(users, ", ")} #{says}. Change those files in " <>
          "the same work, then pass again."

      File.exists?(Path.join(root, plan)) ->
        "#{path} is removed, but its plan #{plan} is left. Remove the plan in the same work, " <>
          "then pass again."

      true ->
        nil
    end
  end

  # A story is listed in a journey's stage by its `id`, else by its file's name.
  defp listed(id, name) do
    names = [id, name] |> Enum.uniq() |> Enum.map_join("|", &Regex.escape/1)
    Regex.compile!("^\\s*-\\s+[\"']?(#{names})[\"']?\\s*$", "m")
  end

  defp removed_id(git, base, path) do
    with {content, 0} <- git.(["show", "#{base}:#{path}"]),
         [_all, id] <- Regex.run(~r/^id:\s*["']?([^"'\s]+)/m, content) do
      id
    else
      _none -> nil
    end
  end

  defp passed?(snapshot, step), do: Parts.found(snapshot, step)["status"] == "pass"
end
