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
  def status(%{name: "interview"}, snapshot) do
    rounds = rounds(snapshot)

    cond do
      open(rounds) -> :done
      Parts.found(snapshot, "interview")["status"] == "pass" -> :done
      true -> %{note: note(rounds)}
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

  def status(%{name: "queue"}, snapshot),
    do: if(Parts.found(snapshot, "queue"), do: :done, else: %{})

  @impl true
  def perform("promote", %{"root" => root, "id" => id}, snapshot) do
    written = written(root, snapshot[:main])

    case Enum.find_value(written, &refused(root, &1)) do
      nil when snapshot.commits > 0 ->
        root |> Checkout.promote(snapshot, id, [], true) |> Map.put("written", written)

      nil ->
        refused("Nothing is committed. Write the files, commit them with git, and pass again.")

      why ->
        refused(why)
    end
  end

  # Each story and journey the interview wrote, at the back of the server's
  # queue by its id: the server reads its file when a loop pulls it.
  def perform("queue", work, snapshot) do
    queued =
      for path <- Parts.found(snapshot, "promote")["written"] || [],
          [_, _, folder, id] = Regex.run(@files, path) do
        kind = if folder == "stories", do: "story", else: "journey"

        # Seen live: four stories with no enforced scenario were queued, and each
        # stopped at its first step for having no criteria.
        if kind == "story" and unbuilt?(work["root"], path),
          do: "story #{id}: not queued, no scenario is enforced",
          else: "#{kind} #{id}: #{inspect(Workflow.Works.hand_in(%{"kind" => kind, "id" => id}))}"
      end

    Workflow.Run.next_in_slot()
    %{"status" => "queued", "note" => Enum.join(queued, ", ")}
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

  defp note([]), do: "Interview the person about this. Ask your first round with `ask`."

  defp note(rounds) do
    said =
      for round <- rounds, {q, i} <- Enum.with_index(round["questions"], 1) do
        answer = Enum.at(round["answers"], i - 1)["answer"]
        "Round #{round["round"]}, #{i}. #{q["title"]}\n#{q["body"]}\nAnswer: #{answer}"
      end

    "The person answered. Every round so far:\n\n" <>
      Enum.join(said, "\n\n") <>
      "\n\nAsk the next round with `ask`, or, with nothing left assumed, write the file, " <>
      "commit it, and call `decide` with pass."
  end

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
end
