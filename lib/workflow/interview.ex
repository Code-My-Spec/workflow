defmodule Workflow.Interview do
  @moduledoc """
  An interview, and the project's personas: the product manager asks the person
  rounds of questions (`interview`), each answered on the work's page while the
  work waits on its `answers` event (`answers`), until it writes the story,
  journey or persona files and passes. The system then merges them into the
  main copy (`promote`), and an interview's stories and journeys are queued to
  be built (`queue`).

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

    case Enum.find_value(written, &refused(root, &1)) do
      nil when snapshot.commits > 0 ->
        root |> Checkout.promote(snapshot, id) |> Map.put("written", written)

      nil ->
        refused("Nothing is committed. Write the files, commit them with git, and pass again.")

      why ->
        refused(why)
    end
  end

  @doc """
  Hands in each story and journey among `written`, at the back of the server's
  queue by its id. Called once the interview has ended. Seen live: handed in
  from a step of the interview, a story of the interview's own id was refused
  as unfinished, and the step said queued.
  """
  def queue(work, written) do
    queued =
      for path <- written,
          [_, _, folder, id] = Regex.run(@files, path) do
        kind = if folder == "stories", do: "story", else: "journey"

        # Seen live: four stories with no enforced scenario were queued, and each
        # stopped at its first step for having no criteria.
        if kind == "story" and unbuilt?(work["repo"] || work["root"], path),
          do: "story #{id}: not queued, no scenario is enforced",
          else: "#{kind} #{id}: #{inspect(Workflow.Works.hand_in(%{"kind" => kind, "id" => id}))}"
      end

    Workflow.Run.next_in_slot()
    Enum.join(queued, ", ")
  end

  defp unbuilt?(root, path) do
    case File.read(Path.join(root || "", path)) do
      {:ok, yml} -> Workflow.StoryFile.criteria(Workflow.StoryFile.read(yml)) in [nil, []]
      {:error, _gone} -> false
    end
  end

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

  defp passed?(snapshot, step), do: Parts.found(snapshot, step)["status"] == "pass"
end
