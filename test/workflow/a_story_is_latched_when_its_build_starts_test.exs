defmodule Workflow.AStoryIsLatchedWhenItsBuildStartsTest do
  # John, 2026-12-07: "we just latch that bitch when we start the story."
  use ExUnit.Case

  @moduletag :tmp_dir

  alias Workflow.Checkout

  @story ".code_my_spec/stories/s1.yml"
  @yaml "id: s1\ntitle: One\nrules:\n  - scenarios:\n      - id: a\n        enforce: true\n"

  setup %{tmp_dir: dir} do
    was = Application.get_env(:workflow, :cmd)

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :cmd, was),
        else: Application.delete_env(:workflow, :cmd)
    end)

    main = Path.join(dir, "main")
    File.mkdir_p!(Path.join(main, ".code_my_spec/stories"))
    git(main, ~w(init -q -b main))
    git(main, ~w(config user.name t))
    git(main, ~w(config user.email t@example.com))
    File.write!(Path.join(main, @story), @yaml)
    git(main, ~w(add -A))
    git(main, ~w(commit -q -m first))

    copy = Path.join(dir, "copy")
    git(main, ["worktree", "add", "-q", "-b", "s1", copy])
    %{main: main, copy: copy}
  end

  defp git(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(out)
  end

  # The project's `just latch story <name>`: `said` and `status`, the file latched on 0.
  defp just(said, status) do
    test = self()

    Application.put_env(:workflow, :cmd, fn
      "just", ["latch", "story", name] = args, opts ->
        send(test, {:just, args})
        path = Path.join(opts[:cd], ".code_my_spec/stories/#{name}.yml")

        if status == 0 and said =~ "latched 1",
          do: File.write!(path, File.read!(path) <> "        latch: true\n")

        {said, status}

      command, args, opts ->
        System.cmd(command, args, opts)
    end)
  end

  test "a story's enforced scenarios are latched in its copy, committed as the latch", %{
    copy: copy
  } do
    just("latched 1", 0)

    assert Checkout.latch(copy, %{"kind" => "story", "id" => "s1"}) == :ok
    assert_received {:just, ["latch", "story", "s1"]}
    assert File.read!(Path.join(copy, @story)) =~ "latch: true"
    assert git(copy, ~w(status --porcelain)) == ""
    assert git(copy, ~w(log -1 --format=%s)) == "latch s1"
  end

  test "nothing is committed with no recipe, nothing to latch, or a work that is no story", %{
    copy: copy
  } do
    head = git(copy, ~w(rev-parse HEAD))

    just("error: Justfile does not contain recipe `latch`", 1)
    assert Checkout.latch(copy, %{"kind" => "story", "id" => "s1"}) == :ok

    just("latched 0", 0)
    assert Checkout.latch(copy, %{"kind" => "story", "id" => "s1"}) == :ok
    assert Checkout.latch(copy, %{"kind" => "story", "id" => "absent"}) == :ok

    just("latched 1", 0)

    for kind <- ~w(journey issue task plan specify),
        do: Checkout.latch(copy, %{"kind" => kind, "id" => "s1"})

    assert git(copy, ~w(rev-parse HEAD)) == head
    assert git(copy, ~w(status --porcelain)) == ""
  end

  test "the latch lands on main with the build; anything else the work did to the story does not",
       %{main: main, copy: copy} do
    just("latched 1", 0)
    Checkout.latch(copy, %{"kind" => "story", "id" => "s1"})

    File.write!(
      Path.join(copy, @story),
      String.replace(File.read!(Path.join(copy, @story)), "One", "Mine")
    )

    File.write!(Path.join(copy, "code.ex"), "built\n")
    git(copy, ~w(add -A))
    git(copy, ~w(commit -q -m built))

    assert %{"status" => "promoted"} = Checkout.promote(copy, %{main_copy: main}, "s1")

    landed = File.read!(Path.join(main, @story))
    assert landed == @yaml <> "        latch: true\n"
    assert File.read!(Path.join(main, "code.ex")) == "built\n"
    assert git(main, ~w(status --porcelain)) == ""
  end

  test "a story changed on main since so the latch does not apply stops the work, nothing landed",
       %{main: main, copy: copy} do
    just("latched 1", 0)
    Checkout.latch(copy, %{"kind" => "story", "id" => "s1"})
    File.write!(Path.join(copy, "code.ex"), "built\n")
    git(copy, ~w(add -A))
    git(copy, ~w(commit -q -m built))

    rewritten = "id: s1\ntitle: One\nrules: []\n"
    File.write!(Path.join(main, @story), rewritten)
    git(main, ~w(commit -q -am respecified))
    head = git(main, ~w(rev-parse HEAD))

    assert %{"status" => "conflicted", "note" => note} =
             Checkout.promote(copy, %{main_copy: main}, "s1")

    assert note =~ "no longer applies"
    assert git(main, ~w(rev-parse HEAD)) == head
    assert git(main, ~w(status --porcelain)) == ""
    refute File.exists?(Path.join(main, "code.ex"))
  end

  test "a commit that only carries the latch's name lands nothing on the story", %{
    main: main,
    copy: copy
  } do
    path = Path.join(copy, @story)
    File.write!(path, String.replace(File.read!(path), "enforce: true", "enforce: false"))
    git(copy, ~w(add -A))
    git(copy, ["commit", "-q", "-m", "latch s1"])

    assert %{"status" => "promoted"} = Checkout.promote(copy, %{main_copy: main}, "s1")
    assert File.read!(Path.join(main, @story)) == @yaml
  end

  test "a journey's stages are latched the same way, and the latch lands", %{
    main: main,
    copy: copy
  } do
    journey = ".code_my_spec/journeys/j1.yml"
    stages = "slug: j1\nstages:\n  - id: one\n"
    File.mkdir_p!(Path.join(main, ".code_my_spec/journeys"))
    File.write!(Path.join(main, journey), stages)
    git(main, ~w(add -A))
    git(main, ~w(commit -q -m journey))
    git(copy, ~w(merge -q main))

    test = self()

    Application.put_env(:workflow, :cmd, fn
      "just", ["latch", "journey", "j1"] = args, opts ->
        send(test, {:just, args})
        File.write!(Path.join(opts[:cd], journey), stages <> "    latch: true\n")
        {"latched 1 of journey j1", 0}

      command, args, opts ->
        System.cmd(command, args, opts)
    end)

    assert Checkout.latch(copy, %{"kind" => "journey", "id" => "j1"}) == :ok
    assert_received {:just, ["latch", "journey", "j1"]}
    assert git(copy, ~w(log -1 --format=%s)) == "latch j1"

    assert %{"status" => "promoted"} = Checkout.promote(copy, %{main_copy: main}, "j1")
    assert File.read!(Path.join(main, journey)) == stages <> "    latch: true\n"
  end
end
