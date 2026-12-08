defmodule Workflow.InterviewTest do
  use ExUnit.Case, async: true

  alias Workflow.Checkout
  alias Workflow.Interview

  @moduletag :tmp_dir

  @questions [%{"title" => "Who is it for?", "body" => "Pick one.", "recommended" => "Owners"}]

  defp current(results, template \\ Interview),
    do: Workflow.current(template, %{head: "h", main: "main", commits: 0, results: results})

  defp asked(n, answers \\ nil) do
    round = %{"round" => n, "url" => "https://x/works/w", "questions" => @questions}
    if answers, do: Map.put(round, "answers", answers), else: round
  end

  test "the product manager interviews first, with the ask tool's word and its own kind of agent" do
    assert %{name: "interview", actor: :product, agent: %{asks: true, tools: tools}, note: note} =
             current(%{})

    assert note =~ "first round"
    assert :write in tools
    refute :edit in tools
  end

  test "an open round waits on its answers, whatever was decided; answered, they go back with every round" do
    open = %{"rounds" => [asked(1)], "h" => %{"interview" => %{"status" => "pass"}}}
    assert %{name: "answers", actor: :external, note: waiting} = current(open)
    assert waiting =~ "https://x/works/w"

    answered = %{"rounds" => [asked(1, [%{"title" => "Who is it for?", "answer" => "Renters"}])]}
    assert %{name: "interview", note: note} = current(answered)
    assert note =~ "Who is it for?"
    assert note =~ "Answer: Renters"
  end

  test "an interview asks three rounds and is told the third was the last; personas name no limit",
       %{
         tmp_dir: root
       } do
    answer = [%{"title" => "Who is it for?", "answer" => "Renters"}]
    three = %{"rounds" => for(n <- 1..3, do: asked(n, answer))}

    assert %{name: "interview", note: note} = current(three)
    assert note =~ "That was the last round"
    assert %{note: more} = current(three, {Interview, "personas"})
    assert more =~ "Ask the next round"

    System.cmd("git", ["init", "-q"], cd: root)
    Checkout.update(root, "w", fn _ -> three end)
    assert {:error, refused} = Interview.room(root, "w", 3)
    assert refused =~ "no more go to the person"
    assert Interview.room(root, "w", nil) == :ok
    assert Interview.room(root, "w", 4) == :ok
  end

  test "a rejection still owed goes to the interview's agent, even where it passed at the tree" do
    passed = %{
      "rounds" => [asked(1, [])],
      "rejected" => "Cards, not a table.",
      "h" => %{"interview" => %{"status" => "pass"}}
    }

    assert %{name: "interview", note: note} = current(passed)
    assert note =~ "rejected"
    assert note =~ "Cards, not a table."
  end

  test "passed with every round answered it is promoted, then done; personas end at promote" do
    passed = %{"rounds" => [asked(1, [])], "h" => %{"interview" => %{"status" => "pass"}}}
    assert %{name: "promote", actor: :system} = current(passed)

    refused = put_in(passed, ["h", "promote"], %{"status" => "refused", "note" => "no enforce"})
    assert %{name: "interview", note: "no enforce"} = current(refused)

    promoted = put_in(passed, ["h", "promote"], %{"status" => "promoted"})
    assert current(promoted) == nil
    assert current(promoted, {Interview, "personas"}) == nil
    assert current(promoted, {Interview, "design-system"}) == nil
    assert %{name: "interview", actor: :designer} = current(%{}, {Interview, "design-system"})
  end

  defp repo(dir) do
    git = fn args -> {_, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true) end
    git.(["init", "-q", "-b", "main"])
    git.(["config", "user.name", "t"])
    git.(["config", "user.email", "t@example.com"])
    git.(["commit", "-q", "--allow-empty", "-m", "first"])
    git
  end

  test "a round asked is kept under no tree, and its answers are put on it", %{tmp_dir: dir} do
    repo(dir)
    :ok = Interview.asked(dir, "w", %{"round" => 1, "url" => "u"}, @questions)

    assert [%{"round" => 1, "questions" => @questions} = asked] =
             Checkout.snapshot(dir, "w").results["rounds"]

    refute Map.has_key?(asked, "answers")

    :ok = Interview.answered(dir, "w", %{"round" => 1, "answers" => [%{"answer" => "yes"}]})

    assert [%{"answers" => [%{"answer" => "yes"}]}] =
             Checkout.snapshot(dir, "w").results["rounds"]
  end

  test "a story file with a scenario that does not say enforce is refused at promote; nothing committed is too",
       %{tmp_dir: dir} do
    git = repo(dir)
    work = %{"root" => dir, "id" => "w"}
    snapshot = %{main: "main", commits: 0, results: %{}}

    assert %{"status" => "refused", "note" => nothing} =
             Interview.perform("promote", work, snapshot)

    assert nothing =~ "Nothing is committed"

    git.(["checkout", "-q", "-b", "interview/w"])
    File.mkdir_p!(Path.join(dir, ".code_my_spec/stories"))

    File.write!(Path.join(dir, ".code_my_spec/stories/s.yml"), """
    title: Sign in
    rules:
      - rule: A person signs in
        scenarios:
          - happy_path: They sign in
    """)

    git.(["add", "-A"])
    git.(["commit", "-q", "-m", "story"])

    assert %{"status" => "refused", "note" => note} =
             Interview.perform("promote", work, %{snapshot | commits: 1})

    assert note =~ ".code_my_spec/stories/s.yml"
    assert note =~ "enforce"
  end

  test "only a file that is new, or ready for something else than it was on main, is handed in when the work lands; one deleted or only marked is not",
       %{tmp_dir: dir} do
    git = repo(dir)
    stories = Path.join(dir, ".code_my_spec/stories")
    File.mkdir_p!(stories)
    stub = "title: T\nstory: As an owner, I want x so that y.\njourney: j\nrules:\n"

    specified =
      stub <>
        "  - rule: R\n    scenarios:\n      - happy_path: H\n        enforce: true\n"

    for name <- ~w(deleted marked grown),
        do: File.write!(Path.join(stories, name <> ".yml"), specified)

    File.write!(Path.join(stories, "specified.yml"), stub)
    git.(["add", "-A"])
    git.(["commit", "-q", "-m", "stories"])
    git.(["checkout", "-q", "-b", "interview/w"])

    File.rm!(Path.join(stories, "deleted.yml"))
    File.write!(Path.join(stories, "marked.yml"), specified <> "built: true\n")
    File.write!(Path.join(stories, "grown.yml"), specified <> "questions:\n  - One more thing\n")
    File.write!(Path.join(stories, "specified.yml"), specified)
    File.write!(Path.join(stories, "new.yml"), stub)
    git.(["add", "-A"])
    git.(["commit", "-q", "-m", "cleanup"])

    written =
      for name <- ~w(deleted grown marked new specified), do: ".code_my_spec/stories/#{name}.yml"

    assert Interview.moved(dir, "main", written) ==
             for(name <- ~w(grown new specified), do: ".code_my_spec/stories/#{name}.yml")

    assert Interview.queue(%{"root" => dir}, [".code_my_spec/stories/deleted.yml"]) ==
             "story deleted: not queued, its file is gone"
  end

  test "a story or journey whose question is closed with nothing to build changed is not handed in; one whose scenarios changed with it is",
       %{tmp_dir: dir} do
    git = repo(dir)
    stories = Path.join(dir, ".code_my_spec/stories")
    journeys = Path.join(dir, ".code_my_spec/journeys")
    File.mkdir_p!(stories)
    File.mkdir_p!(journeys)

    story =
      "title: T\nstory: As an owner, I want x so that y.\njourney: j\nrules:\n" <>
        "  - rule: R\n    scenarios:\n      - happy_path: H\n        enforce: true\n"

    journey = "name: J\nstages:\n  - name: One\n    done_when: it is done\n"
    asked = "questions:\n  - Should it also do z?\n"

    for name <- ~w(taken_back answered),
        do: File.write!(Path.join(stories, name <> ".yml"), story <> asked)

    for name <- ~w(taken_back answered),
        do: File.write!(Path.join(journeys, name <> ".yml"), journey <> asked)

    git.(["add", "-A"])
    git.(["commit", "-q", "-m", "asked"])
    git.(["checkout", "-q", "-b", "interview/w"])

    File.write!(Path.join(stories, "taken_back.yml"), story)
    File.write!(Path.join(journeys, "taken_back.yml"), journey)

    File.write!(
      Path.join(stories, "answered.yml"),
      story <> "      - also: Z\n        enforce: true\n"
    )

    File.write!(
      Path.join(journeys, "answered.yml"),
      journey <> "  - name: Two\n    done_when: z is done\n"
    )

    git.(["add", "-A"])
    git.(["commit", "-q", "-m", "closed"])

    written =
      for folder <- ~w(journeys stories),
          name <- ~w(answered taken_back),
          do: ".code_my_spec/#{folder}/#{name}.yml"

    assert Interview.moved(dir, "main", written) ==
             [".code_my_spec/journeys/answered.yml", ".code_my_spec/stories/answered.yml"]
  end

  test "a story the interview wrote with no enforced scenario is not queued", %{tmp_dir: dir} do
    path = ".code_my_spec/stories/s.yml"
    File.mkdir_p!(Path.join(dir, ".code_my_spec/stories"))

    File.write!(Path.join(dir, path), """
    id: s
    title: Sign in
    rules:
      - rule: A person signs in
        scenarios:
          - happy_path: They sign in
            enforce: "false"
    """)

    assert Interview.queue(%{"root" => dir}, [path]) ==
             "story s: not queued, no scenario is enforced"
  end

  test "a file says what it is ready for: a stub is specified, a specified one is built" do
    stub =
      "title: Sign in\nstory: As an owner, I want to sign in so that I reach my books.\njourney: j\nrules:\n"

    assert Workflow.Write.refused(stub) == nil
    assert Interview.ready("story", {:ok, stub}) == :stub

    specified =
      stub <>
        "  - rule: A person signs in\n    scenarios:\n      - happy_path: They sign in\n        enforce: true\n"

    assert Interview.ready("story", {:ok, specified}) == :build
    assert Interview.ready("story", {:ok, String.replace(specified, "true", "false")}) == :unbuilt
    asked = specified <> "questions:\n  - Their own servers are listed too\n"
    assert Interview.ready("story", {:ok, asked}) == :stub
    assert Interview.ready("story", {:ok, specified <> "questions: []\n"}) == :build

    journey = """
    slug: j
    title: "From nothing to signed in"
    after: [first]
    stages:
      - id: arrives
        name: Arrives
        stories: [a, b]
      - id: signs-in
        name: Signs in
        done_when: "The person sees their books"
        stories:
          - c
    """

    assert Interview.ready("journey", {:ok, journey}) == :stub

    whole =
      String.replace(
        journey,
        "    name: Arrives\n",
        "    name: Arrives\n    done_when: \"They see the sign-in page\"\n"
      )

    assert Interview.ready("journey", {:ok, whole}) == :build

    assert Interview.ready(
             "journey",
             {:ok, whole <> "questions:\n  - What replaces the last stage?\n"}
           ) == :stub

    assert Interview.ready("journey", {:ok, "slug: j\ntitle: T\n"}) == :stub
    assert Interview.ready("journey", {:error, :enoent}) == :build
  end

  test "a specification conversation is its own kind: the product manager's, three rounds, its own method" do
    assert %{name: "interview", actor: :product, agent: %{asks: true, brief: brief, rounds: 3}} =
             current(%{}, {Interview, "specify"})

    assert brief =~ "specification conversation for one story or one journey"
    assert Workflow.Run.template("specify") == {Interview, "specify"}

    assert %{agent: %{brief: intake}} = current(%{})
    assert intake =~ "This work is intake"
    assert intake =~ "Write no rules and no scenarios"
  end

  test "with no agent named for them, the product manager runs on Fable and the designer on Opus 4.7" do
    work = %{
      "root" => ".",
      "agents" => %{"coder" => %{"provider" => "claude-code", "model" => "x"}}
    }

    model = fn actor ->
      {:ok, {_module, config}} = Workflow.Agents.provider(%{actor: actor}, work)
      inspect(config, limit: :infinity)
    end

    assert model.(:product) =~ "claude-opus-5-5"
    assert model.(:designer) =~ "claude-opus-4-7"
    refute model.(:coder) =~ "claude-opus-4-7"
  end

  # Seen live (2026-12-07): a journey deleted while eight stories still named it
  # turned main red for three runs, and its plan was left behind.
  test "a landing that removes a journey or story something still names, or leaves its plan, is refused",
       %{tmp_dir: dir} do
    git = repo(dir)
    work = %{"root" => dir, "id" => "w"}
    snapshot = %{main: "main", commits: 1, results: %{}}
    base = Path.join(dir, ".code_my_spec")
    for folder <- ~w(stories journeys plans), do: File.mkdir_p!(Path.join(base, folder))

    story = "id: s1\ntitle: One\njourney: j1\nrules: []\n"
    File.write!(Path.join(base, "stories/one.yml"), story)

    File.write!(
      Path.join(base, "journeys/j1.yml"),
      "slug: j1\nstages:\n  - id: a\n    stories:\n      - s1\n"
    )

    File.write!(Path.join(base, "plans/j1.json"), "{}")
    git.(["add", "-A"])
    git.(["commit", "-q", "-m", "files"])
    git.(["checkout", "-q", "-b", "interview/w"])

    git.(["rm", "-q", ".code_my_spec/journeys/j1.yml"])
    git.(["commit", "-q", "-m", "journey gone"])
    assert %{"status" => "refused", "note" => note} = Interview.perform("promote", work, snapshot)
    assert note =~ ".code_my_spec/stories/one.yml still names it as its journey"

    File.write!(Path.join(base, "stories/one.yml"), String.replace(story, "journey: j1\n", ""))
    git.(["commit", "-q", "-am", "story no longer names it"])
    assert %{"status" => "refused", "note" => note} = Interview.perform("promote", work, snapshot)
    assert note =~ "its plan .code_my_spec/plans/j1.json is left"

    git.(["rm", "-q", ".code_my_spec/plans/j1.json"])
    git.(["commit", "-q", "-m", "plan gone"])
    # Nothing left behind: it goes on to the merge (here, to the rule before it).
    assert %{"status" => "refused", "note" => "Nothing is committed" <> _rest} =
             Interview.perform("promote", work, %{snapshot | commits: 0})
  end

  test "a landing that removes a story a journey's stage still lists is refused", %{tmp_dir: dir} do
    git = repo(dir)
    base = Path.join(dir, ".code_my_spec")
    for folder <- ~w(stories journeys), do: File.mkdir_p!(Path.join(base, folder))
    File.write!(Path.join(base, "stories/one.yml"), "id: s1\ntitle: One\nrules: []\n")

    File.write!(
      Path.join(base, "journeys/j1.yml"),
      "slug: j1\nstages:\n  - id: a\n    stories:\n      - s1\n"
    )

    git.(["add", "-A"])
    git.(["commit", "-q", "-m", "files"])
    git.(["checkout", "-q", "-b", "interview/w"])
    git.(["rm", "-q", ".code_my_spec/stories/one.yml"])
    git.(["commit", "-q", "-m", "story gone"])

    assert %{"status" => "refused", "note" => note} =
             Interview.perform("promote", %{"root" => dir, "id" => "w"}, %{
               main: "main",
               commits: 1,
               results: %{}
             })

    assert note =~ ".code_my_spec/journeys/j1.yml still lists it in a stage"
  end

  # Seen in the auction drill (2026-12-07): an ask that was not the product
  # manager's to do was pushed until it committed a notes file.
  test "an ask passed with nothing committed ends there; any other work is told to commit",
       %{tmp_dir: dir} do
    repo(dir)
    snapshot = %{main: "main", commits: 0, results: %{}}

    assert %{"status" => "promoted"} =
             Interview.perform("promote", %{"root" => dir, "id" => "ask-55a0f3e2"}, snapshot)

    assert %{"status" => "refused"} =
             Interview.perform("promote", %{"root" => dir, "id" => "w"}, snapshot)
  end
end
