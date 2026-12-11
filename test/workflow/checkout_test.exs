defmodule Workflow.CheckoutTest do
  use ExUnit.Case

  @moduletag :tmp_dir

  alias Workflow.Checkout
  import Workflow.Settled

  # The loop's background work is waited on (`idle/0`): none is left from a test before.
  setup do
    Workflow.Tellings.quiet()
    on_exit(&Workflow.Tellings.quiet/0)
  end

  # A checkout at tree `tree`, in the git directory `dir`, with `just` exiting `status`.
  defp fake(dir, tree, status) do
    test = self()

    Application.put_env(:workflow, :cmd, fn command, args, opts ->
      case {command, args} do
        {"git", ["rev-parse", "--path-format=absolute", "--git-common-dir"]} ->
          {dir <> "\n", 0}

        {"git", ["rev-parse", "HEAD^{tree}"]} ->
          {"#{tree}\n", 0}

        # No story file changed in these checkouts.
        {"git", ["diff", "--raw", "--no-abbrev", "HEAD..." <> _]} ->
          {"", 0}

        {"git", ["diff", "--name-only", "HEAD..." <> _]} ->
          {"", 0}

        {"git", ["merge" | _]} ->
          {"Already up to date.", 0}

        {"just", [recipe, analysis_dir]} ->
          send(test, {:just, recipe, analysis_dir, opts[:cd]})
          {"output", status}
      end
    end)

    on_exit(fn -> Application.delete_env(:workflow, :cmd) end)
  end

  defp analysis_dir(dir, tree), do: Path.join([dir, "workflow", "analysis", tree])

  # A repository with one commit holding `files`, by real git.
  defp repo_with(main, files) do
    git = fn args -> {_, 0} = System.cmd("git", args, cd: main, stderr_to_stdout: true) end
    File.mkdir_p!(main)
    for {path, content} <- files, do: File.write!(Path.join(main, path), content)
    git.(["init", "-q", "-b", "main"])
    git.(["config", "user.name", "t"])
    git.(["config", "user.email", "t@example.com"])
    git.(["add", "-A"])
    git.(["commit", "-q", "--allow-empty", "-m", "first"])
    main
  end

  test "copy-lifecycle-recipes: a real project's copy-setup runs once in a new copy, its copy-teardown before the copy goes",
       %{tmp_dir: dir} do
    # Stand-in recipes, each leaving a mark beside the repository: nothing real is set up or dropped.
    marks = Path.join(dir, "marks")

    justfile = """
    copy-setup:
        echo setup >> "#{marks}"

    copy-teardown:
        echo teardown >> "#{marks}"
    """

    main = repo_with(Path.join(dir, "main"), [{"justfile", justfile}])

    assert Checkout.own(main, "issue", "i1", nil) == main <> "-i1"
    assert Checkout.own(main, "issue", "i1", nil) == main <> "-i1"
    assert File.read!(marks) == "setup\n"

    assert :ok = Checkout.disown(main, "issue", "i1")
    assert File.read!(marks) == "setup\nteardown\n"
    refute File.dir?(main <> "-i1")
  end

  test "work-copy-serves-its-styles: a new copy runs the project's copy-build after its copy-setup, so its app serves built assets",
       %{tmp_dir: dir} do
    # Stand-in recipes: copy-build is where a Phoenix project builds app.css; nothing real is built.
    marks = Path.join(dir, "marks")

    justfile = """
    copy-setup:
        echo setup >> "#{marks}"

    copy-build:
        echo build >> "#{marks}"

    copy-teardown:
    """

    main = repo_with(Path.join(dir, "main"), [{"justfile", justfile}])

    assert Checkout.own(main, "issue", "i1", nil) == main <> "-i1"
    assert File.read!(marks) == "setup\nbuild\n"
  end

  test "work-copy-serves-its-styles: the loop asks for the build only by the recipe name copy-build, never mix",
       %{tmp_dir: dir} do
    test = self()

    Application.put_env(:workflow, :cmd, fn command, args, opts ->
      case {command, args} do
        {"just", [recipe]} -> send(test, {:ran, command, recipe, opts[:cd]})
        _git -> send(test, {:ran, command, args, opts[:cd]})
      end

      {"", 0}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :cmd) end)

    main = Path.join(dir, "main")
    File.mkdir_p!(main)
    Checkout.own(main, "issue", "i1", "app")

    here = Path.join(main <> "-i1", "app")
    assert_received {:ran, "just", "copy-setup", ^here}
    assert_received {:ran, "just", "copy-build", ^here}
    refute_received {:ran, "mix", _, _}
  end

  test "work-copy-serves-its-styles: a project with no copy-build recipe gets its copy as before",
       %{tmp_dir: dir} do
    main = repo_with(Path.join(dir, "main"), [{"justfile", "copy-setup:\n\ncopy-teardown:\n"}])

    assert Checkout.own(main, "issue", "i1", nil) == main <> "-i1"
    assert File.dir?(main <> "-i1")
  end

  test "work-copy-serves-its-styles: a copy-build that fails stops the copy, saying so",
       %{tmp_dir: dir} do
    main =
      repo_with(Path.join(dir, "main"), [
        {"justfile", "copy-setup:\n\ncopy-build:\n    exit 4\n\ncopy-teardown:\n"}
      ])

    assert {:error, why} = Checkout.own(main, "issue", "i1", nil)
    assert why =~ "`just copy-build` failed"
    assert why =~ "exit 4"
    refute why =~ "copy-setup"
    refute File.dir?(main <> "-i1")
  end

  test "copy-lifecycle-recipes: a real project with no copy-setup recipe says so, and leaves no copy",
       %{tmp_dir: dir} do
    main = repo_with(Path.join(dir, "main"), [{"justfile", "certify dir:\n    true\n"}])

    assert {:error, why} = Checkout.own(main, "issue", "i1", nil)
    assert why =~ "this project has no copy-setup recipe"
    refute File.dir?(main <> "-i1")

    {branches, 0} = System.cmd("git", ["branch", "--list", "issue/i1"], cd: main)
    assert branches == ""
  end

  test "copy-lifecycle-recipes: a real copy-teardown that fails still has the copy and its branch removed",
       %{tmp_dir: dir} do
    main =
      repo_with(Path.join(dir, "main"), [
        {"justfile", "copy-setup:\n\ncopy-teardown:\n    exit 3\n"}
      ])

    assert Checkout.own(main, "issue", "i1", nil) == main <> "-i1"
    assert :ok = Checkout.remove(main, "issue", "i1")
    refute File.dir?(main <> "-i1")

    {branches, 0} = System.cmd("git", ["branch", "--list", "issue/i1"], cd: main)
    assert branches == ""
  end

  # The run folders at `tree`, oldest first.
  test "certify analyses the project with the recipe certify, handed its folder at the tree",
       %{tmp_dir: dir} do
    fake(dir, "t1", 0)

    assert %{"status" => "passed", "dir" => run} =
             Checkout.certify("/root", %{main: "trunk"}, "proj", "i1")

    assert_received {:just, "certify", ^run, "/root/proj"}
    assert run == Path.join(analysis_dir(dir, "t1"), "certify")
  end

  test "test analyses the project with the recipe run, handed its folder at the tree",
       %{tmp_dir: dir} do
    fake(dir, "t1", 0)

    assert %{"status" => "passed", "dir" => run} = Checkout.test("/root", "proj", "i1")

    assert_received {:just, "run", ^run, "/root/proj"}
    assert run == Path.join(analysis_dir(dir, "t1"), "run")
  end

  test "just exiting non-zero with no SARIF error result fails the step with its output", %{
    tmp_dir: dir
  } do
    fake(dir, "t1", 1)

    assert %{"status" => "failed", "note" => "output"} = Checkout.test("/root", nil, "i1")
  end

  test "keep keeps the work beside its results, less agent and agents; a second keep replaces it",
       %{tmp_dir: dir} do
    Application.put_env(:workflow, :cmd, fn
      "git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], _opts ->
        {dir <> "\n", 0}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :cmd) end)

    work = %{
      "kind" => "story",
      "id" => "s1",
      "criteria" => ["a"],
      "agent" => %{"provider" => "anthropic", "key" => "secret"},
      "agents" => %{"reviewer" => %{"provider" => "anthropic", "key" => "secret"}}
    }

    Checkout.keep("/root", "s1", work)

    assert Checkout.kept("/root", "s1") == Map.drop(work, ["agent", "agents"])

    Checkout.keep("/root", "s1", %{"kind" => "story", "id" => "s1", "criteria" => ["b"]})
    assert Checkout.kept("/root", "s1")["criteria"] == ["b"]
  end

  # A checkout at tree t1 whose `just` writes `text` as an error result into the folder it is handed.
  # What the manager was told, once the loop's background telling has ended.
  defp told do
    idle()
    Workflow.Messages.unread("manager")
  end

  test "a recipe's exit is its verdict, and what it printed is the note; the loop reads no file it left",
       %{tmp_dir: dir} do
    fake(dir, "t1", 1)

    assert %{"status" => "failed", "note" => "output", "dir" => run} =
             Checkout.certify("/root", %{main: "trunk"}, "proj", "i1")

    # An error result left in the folder changes nothing: exit 0 is passed, and it runs each time asked.
    fake(dir, "t1", 0)
    File.write!(Path.join(run, "compiler.sarif"), ~s({"runs":[{"results":[{"level":"error"}]}]}))

    assert Checkout.certify("/root", %{main: "trunk"}, "proj", "i1") ==
             %{"status" => "passed", "dir" => run}

    assert_received {:just, "certify", ^run, "/root/proj"}
    assert_received {:just, "certify", ^run, "/root/proj"}
  end

  test "a failed recipe's output the note cuts off is kept whole in its folder, and the note says where",
       %{tmp_dir: dir} do
    fake(dir, "t1", 1)
    cmd = Application.get_env(:workflow, :cmd)
    long = "the error\n" <> String.duplicate("x", 5000)

    Application.put_env(:workflow, :cmd, fn
      "just", _args, _opts -> {long, 1}
      command, args, opts -> cmd.(command, args, opts)
    end)

    assert %{"status" => "failed", "note" => note, "dir" => run} =
             Checkout.test("/root", nil, "i1")

    refute note =~ "the error"
    assert note =~ Path.join(run, "output.log")
    assert File.read!(Path.join(run, "output.log")) == long
  end

  test "a check that failed at the tree is forgotten, to be run there again, once a tree",
       %{tmp_dir: dir} do
    fake(dir, "t1", 1)
    Checkout.record("/root", "i1", "run", %{"status" => "failed"})
    Checkout.record("/root", "i1", "by", %{"step" => "work"})

    assert Checkout.retry("/root", "i1", ["run", "certify"]) == ["run"]
    assert Checkout.retry("/root", "i1", ["run", "certify"]) == []

    Checkout.record("/root", "i1", "run", %{"status" => "failed"})
    assert Checkout.retry("/root", "i1", ["run", "certify"]) == []
  end

  test "push-to-dev: criterion 1", %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git.(dir, ["init", "--bare", remote])
    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "origin", remote])
    git.(main, ["commit", "--allow-empty", "-m", "first"])
    git.(main, ["worktree", "add", "-b", "story/w1", work])
    git.(work, ["commit", "--allow-empty", "-m", "work"])

    assert %{"status" => "promoted"} = Checkout.promote(work, %{main_copy: main})
    assert git.(remote, ["rev-parse", "dev"]) == git.(main, ["rev-parse", "HEAD"])
  end

  test "push-to-dev: criterion 2", %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    main = Path.join(dir, "main")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["commit", "--allow-empty", "-m", "first"])
    git.(main, ["worktree", "add", "-b", "story/w1", work])
    git.(work, ["commit", "--allow-empty", "-m", "work"])
    landed = git.(work, ["rev-parse", "HEAD"])

    assert git.(main, ["remote"]) == ""
    assert %{"status" => "promoted"} = Checkout.promote(work, %{main_copy: main})
    assert git.(main, ["merge-base", "--is-ancestor", landed, "HEAD"]) == ""
    assert git.(main, ["remote"]) == ""
  end

  test "push-to-dev: criterion 3", %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    File.mkdir_p!(main)

    git.(dir, ["init", "--bare", remote])
    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "origin", remote])
    git.(main, ["commit", "--allow-empty", "-m", "first"])

    hook = Path.join([remote, "hooks", "pre-receive"])
    File.write!(hook, "#!/bin/sh\necho 'no pushing today' >&2\nexit 1\n")
    File.chmod!(hook, 0o755)

    land = fn id ->
      work = main <> "-" <> id
      git.(main, ["worktree", "add", "-b", "story/" <> id, work])
      git.(work, ["commit", "--allow-empty", "-m", id])
      {work, Checkout.promote(work, %{main_copy: main}), git.(work, ["rev-parse", "HEAD"])}
    end

    {_work, refused, first} = land.("w1")

    assert %{"status" => "promoted", "note" => note} = refused
    assert note =~ "no pushing today"
    assert git.(main, ["merge-base", "--is-ancestor", first, "HEAD"]) == ""

    File.rm!(hook)
    {_work, _result, second} = land.("w2")

    assert git.(remote, ["rev-parse", "dev"]) == git.(main, ["rev-parse", "HEAD"])
    assert git.(remote, ["merge-base", "--is-ancestor", first, "dev"]) == ""
    assert git.(remote, ["merge-base", "--is-ancestor", second, "dev"]) == ""
  end

  test "push-to-dev: the remote and branch come from the push setting", %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git.(dir, ["init", "--bare", remote])
    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "upstream", remote])
    git.(main, ["commit", "--allow-empty", "-m", "first"])
    git.(main, ["worktree", "add", "-b", "story/w1", work])
    git.(work, ["commit", "--allow-empty", "-m", "work"])

    Application.put_env(:workflow, :push, %{"remote" => "upstream", "branch" => "staging"})
    on_exit(fn -> Application.delete_env(:workflow, :push) end)

    assert %{"status" => "promoted"} = promoted = Checkout.promote(work, %{main_copy: main})
    refute Map.has_key?(promoted, "note")
    assert git.(remote, ["rev-parse", "staging"]) == git.(main, ["rev-parse", "HEAD"])
    assert git.(remote, ["branch", "--list", "dev"]) == ""
  end

  test "build-cop: criterion 1 - a refused push after a landing tells the manager, with the remote's output",
       %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    keys = [:manager, :works_dir, :recipients]
    was = for key <- keys, do: {key, Application.get_env(:workflow, key)}

    on_exit(fn ->
      for {key, value} <- was do
        if value,
          do: Application.put_env(:workflow, key, value),
          else: Application.delete_env(:workflow, key)
      end
    end)

    # A manager with no agent is an inbox: what it is told is kept there.
    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))
    Application.put_env(:workflow, :manager, %{"repo" => "/nowhere/repo"})
    Application.delete_env(:workflow, :recipients)

    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git.(dir, ["init", "--bare", remote])
    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "origin", remote])
    git.(main, ["commit", "--allow-empty", "-m", "first"])
    git.(main, ["worktree", "add", "-b", "story/w1", work])
    git.(work, ["commit", "--allow-empty", "-m", "work"])

    hook = Path.join([remote, "hooks", "pre-receive"])
    File.write!(hook, "#!/bin/sh\necho 'ci: red at abc; push refused' >&2\nexit 1\n")
    File.chmod!(hook, 0o755)

    assert %{"status" => "promoted"} = Checkout.promote(work, %{main_copy: main})

    told = told()

    assert [%{"text" => text}] = told
    assert text =~ "ci: red at abc; push refused"
  end

  test "loop-failures: the push-failure message ends by telling the manager to hand in an issue now, without asking",
       %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    keys = [:manager, :works_dir, :recipients]
    was = for key <- keys, do: {key, Application.get_env(:workflow, key)}

    on_exit(fn ->
      for {key, value} <- was do
        if value,
          do: Application.put_env(:workflow, key, value),
          else: Application.delete_env(:workflow, key)
      end
    end)

    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))
    Application.put_env(:workflow, :manager, %{"repo" => "/nowhere/repo"})
    Application.delete_env(:workflow, :recipients)

    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git.(dir, ["init", "--bare", remote])
    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "origin", remote])
    git.(main, ["commit", "--allow-empty", "-m", "first"])
    git.(main, ["worktree", "add", "-b", "story/w1", work])
    git.(work, ["commit", "--allow-empty", "-m", "work"])

    hook = Path.join([remote, "hooks", "pre-receive"])
    File.write!(hook, "#!/bin/sh\necho 'mix format --check-formatted failed' >&2\nexit 1\n")
    File.chmod!(hook, 0o755)

    assert %{"status" => "promoted", "note" => note} = Checkout.promote(work, %{main_copy: main})

    told = told()

    assert [%{"text" => text}] = told
    assert text == note
    assert text =~ "mix format --check-formatted failed"
    assert String.ends_with?(text, "Hand in an issue with this failure now; do not ask first.")
  end

  test "build-cop: criterion 2 - a refused push still counts the landing: the work is done and the main copy keeps the merge",
       %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git.(dir, ["init", "--bare", remote])
    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "origin", remote])
    git.(main, ["commit", "--allow-empty", "-m", "first"])
    git.(main, ["worktree", "add", "-b", "story/w1", work])
    git.(work, ["commit", "--allow-empty", "-m", "work"])
    landed = git.(work, ["rev-parse", "HEAD"])

    hook = Path.join([remote, "hooks", "pre-receive"])
    File.write!(hook, "#!/bin/sh\necho 'ci: red at abc; push refused' >&2\nexit 1\n")
    File.chmod!(hook, 0o755)

    result = Checkout.promote(work, %{main_copy: main})

    assert %{"status" => "promoted"} = result
    assert git.(main, ["merge-base", "--is-ancestor", landed, "HEAD"]) == ""
    assert git.(main, ["status", "--porcelain"]) == ""

    snapshot = %{head: "h", main: "main", results: %{"h" => %{"promote" => result}}}

    assert Workflow.Steps.status(
             %{kind: "merge", name: "promote", on: %{"refused" => "fix", "conflicted" => "fix"}},
             snapshot
           ) == :done
  end

  test "build-cop: criterion 3 - a remote that cannot be reached tells the manager once with git's output, and nothing loops",
       %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    keys = [:manager, :works_dir, :recipients]
    was = for key <- keys, do: {key, Application.get_env(:workflow, key)}

    on_exit(fn ->
      for {key, value} <- was do
        if value,
          do: Application.put_env(:workflow, key, value),
          else: Application.delete_env(:workflow, key)
      end
    end)

    # A manager with no agent is an inbox: what it is told is kept there.
    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))
    Application.put_env(:workflow, :manager, %{"repo" => "/nowhere/repo"})
    Application.delete_env(:workflow, :recipients)

    unreachable = Path.join(dir, "no-such-remote.git")
    main = Path.join(dir, "main")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "origin", unreachable])
    git.(main, ["commit", "--allow-empty", "-m", "first"])
    git.(main, ["worktree", "add", "-b", "story/w1", work])
    git.(work, ["commit", "--allow-empty", "-m", "work"])

    assert %{"status" => "promoted"} = Checkout.promote(work, %{main_copy: main})

    told = told()

    assert [%{"text" => text}] = told
    assert text =~ "does not appear to be a git repository"

    # Nothing retries on a timer: no second message arrives.
    idle()
    assert Workflow.Messages.unread("manager") == []
  end

  test "build-cop: criterion 4 - after a refused push the next landing's one push carries both commits, and nothing is pushed on a timer",
       %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    File.mkdir_p!(main)

    git.(dir, ["init", "--bare", remote])
    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "origin", remote])
    git.(main, ["commit", "--allow-empty", "-m", "first"])

    hook = Path.join([remote, "hooks", "pre-receive"])
    File.write!(hook, "#!/bin/sh\necho 'ci: red at abc; push refused' >&2\nexit 1\n")
    File.chmod!(hook, 0o755)

    land = fn id ->
      work = main <> "-" <> id
      git.(main, ["worktree", "add", "-b", "story/" <> id, work])
      git.(work, ["commit", "--allow-empty", "-m", id])
      Checkout.promote(work, %{main_copy: main})
      git.(work, ["rev-parse", "HEAD"])
    end

    first = land.("w1")

    # Nothing pushes again by itself.
    idle()
    assert git.(remote, ["branch", "--list", "dev"]) == ""

    File.rm!(hook)
    fix = land.("w2")

    assert git.(remote, ["rev-parse", "dev"]) == git.(main, ["rev-parse", "HEAD"])
    assert git.(remote, ["merge-base", "--is-ancestor", first, "dev"]) == ""
    assert git.(remote, ["merge-base", "--is-ancestor", fix, "dev"]) == ""
  end

  test "agents-commit-no-ignored-files: ignored_changes names changed tracked paths only when .gitignore names them all",
       %{tmp_dir: dir} do
    git = fn args -> {_, 0} = System.cmd("git", args, cd: dir) end
    git.(~w(init -q))
    File.mkdir_p!(Path.join(dir, "tmp"))
    File.write!(Path.join(dir, ".gitignore"), "tmp/\n")
    File.write!(Path.join(dir, "tmp/scratch.txt"), "one")
    File.write!(Path.join(dir, "a.ex"), "one")
    git.(~w(add .gitignore a.ex))
    git.(~w(add -f tmp/scratch.txt))
    git.(~w(-c user.name=t -c user.email=t@t commit -q -m first))

    assert Checkout.ignored_changes(dir) == []

    File.write!(Path.join(dir, "tmp/scratch.txt"), "two")
    assert Checkout.ignored_changes(dir) == ["tmp/scratch.txt"]

    File.write!(Path.join(dir, "a.ex"), "two")
    assert Checkout.ignored_changes(dir) == []
  end

  # A copy whose `just` sends the test its env and leaves evidence (exunit.sarif
  # and g1/shot.png) beside an old.sarif already there, exiting `exit`.
  defp leaves_evidence(dir, exit) do
    test = self()
    project = Path.join(dir, "copy")
    evidence = Path.join([project, ".code_my_spec", "evidence"])
    File.mkdir_p!(evidence)
    File.write!(Path.join(evidence, "old.sarif"), "{}")

    Application.put_env(:workflow, :cmd, fn
      "git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], _opts ->
        {dir <> "\n", 0}

      "git", ["rev-parse", "HEAD^{tree}"], _opts ->
        {"t1\n", 0}

      "git", ["rev-parse", "HEAD"], _opts ->
        {"c1\n", 0}

      "git", ["merge" | _], _opts ->
        {"Already up to date.", 0}

      "just", ["--show", _recipe], _opts ->
        {"", 0}

      "just", [_recipe, _run], opts ->
        send(test, {:env, opts[:env]})
        File.mkdir_p!(Path.join(evidence, "g1"))
        File.write!(Path.join(evidence, "exunit.sarif"), "{\"runs\": []}")
        File.write!(Path.join([evidence, "g1", "shot.png"]), "png")
        {"1 test, 1 failure", exit}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :cmd) end)
    {project, evidence}
  end

  # The server line, faked: presign answered with a url per file (or, not
  # answering, gone), and every push sent to the test.
  defp server_line(answers?) do
    test = self()
    was = Application.get_env(:workflow, :server)
    Application.put_env(:workflow, :server, %{"project_id" => "p1"})

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :server, was),
        else: Application.delete_env(:workflow, :server)
    end)

    pid = spawn(fn -> serve(test, answers?) end)
    Process.register(pid, Workflow.Server)
    on_exit(fn -> Process.exit(pid, :kill) end)
    pid
  end

  defp serve(test, answers?) do
    receive do
      {:"$gen_call", from, {:push, "presign", payload}} ->
        send(test, {:presign, payload})
        unless answers?, do: exit(:gone)
        puts = Map.new(payload["files"], &{&1, "https://up.example/#{&1}"})
        GenServer.reply(from, {:ok, %{"puts" => puts}})
        serve(test, answers?)

      {:push, event, payload} ->
        send(test, {:push, event, payload})
        serve(test, answers?)
    end
  end

  defp puts_to_test do
    test = self()

    Application.put_env(:workflow, :http, fn :put, url, opts ->
      send(test, {:put, url, opts})
      {:ok, 200, ""}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :http) end)
  end

  test "the demo is given the evidence context demo/<work id>, and its screenshots are sent up as certify's are",
       %{tmp_dir: dir} do
    {project, evidence} = leaves_evidence(dir, 0)
    server_line(true)
    puts_to_test()

    Checkout.demo(project, nil, "j1")

    assert_received {:env, env}
    assert {"EVIDENCE_CONTEXT", "demo/j1"} in env
    assert_received {:put, "https://up.example/g1/shot.png", _put}
    assert_received {:push, "uploaded", %{"project_id" => "p1", "guids" => ["g1"]}}
    refute File.exists?(Path.join(evidence, "g1"))
  end

  test "the screenshots a demo leaves in its folder go up as the work's slides, under a run of demo/<work id>",
       %{tmp_dir: dir} do
    test = self()
    project = Path.join(dir, "copy")
    File.mkdir_p!(project)
    server_line(true)
    puts_to_test()

    Application.put_env(:workflow, :cmd, fn
      "git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], _opts ->
        {dir <> "\n", 0}

      "git", ["rev-parse", "HEAD^{tree}"], _opts ->
        {"aaaa111\n", 0}

      "git", ["rev-parse", "HEAD"], _opts ->
        {"bbbb222\n", 0}

      "just", ["--show", "demo"], _opts ->
        {"", 0}

      "just", ["demo", shots], _opts ->
        File.mkdir_p!(shots)
        File.write!(Path.join(shots, "1-log-in.png"), "one")
        File.write!(Path.join(shots, "2-ask.png"), "two")
        send(test, :walked)
        {"", 0}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :cmd) end)

    assert %{"status" => "passed"} = Checkout.demo(project, nil, "j1")
    assert_received :walked
    assert_received {:presign, %{"project_id" => "p1", "files" => files}}
    [sarif] = Enum.filter(files, &String.ends_with?(&1, ".sarif"))
    guid = Path.rootname(sarif)

    assert Enum.sort(files) ==
             Enum.sort([sarif, "#{guid}/j1/1-log-in.png", "#{guid}/j1/2-ask.png"])

    assert_received {:put, "https://up.example/" <> ^sarif, put}

    assert %{
             "runs" => [
               %{
                 "automationDetails" => %{"id" => "demo/j1", "guid" => ^guid},
                 "versionControlProvenance" => [
                   %{"revisionId" => "bbbb222", "properties" => %{"tree" => "aaaa111"}}
                 ],
                 "invocations" => [%{"exitCode" => 0}]
               }
             ]
           } = Jason.decode!(put[:body])

    assert_received {:push, "uploaded", %{"guids" => [^guid]}}
    refute File.exists?(Path.join([project, ".code_my_spec", "evidence", guid]))
  end

  test "loop-waits-on-evidence: criterion 6 - certify is given its evidence context and correlation, and the new evidence is presigned, PUT, marked uploaded and deleted",
       %{tmp_dir: dir} do
    {project, evidence} = leaves_evidence(dir, 0)
    server_line(true)
    puts_to_test()

    Checkout.certify(project, %{main: "trunk"}, nil, "i1")

    assert_received {:env, env}
    assert {"EVIDENCE_CONTEXT", "certify/i1"} in env
    assert {"EVIDENCE_CORRELATION", uuid} = List.keyfind(env, "EVIDENCE_CORRELATION", 0)
    assert uuid =~ ~r/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

    assert_received {:presign, %{"project_id" => "p1", "files" => files}}
    # What an earlier step left (a designer's pictures) is sent with it.
    assert Enum.sort(files) == ["exunit.sarif", "g1/shot.png", "old.sarif"]
    assert_received {:put, "https://up.example/exunit.sarif", put}
    assert put[:body] == "{\"runs\": []}"
    refute Keyword.has_key?(put, :auth)
    assert_received {:put, "https://up.example/g1/shot.png", _put}
    assert_received {:push, "uploaded", %{"project_id" => "p1", "guids" => ["g1"]}}

    refute File.exists?(Path.join(evidence, "exunit.sarif"))
    refute File.exists?(Path.join(evidence, "g1"))
    refute File.exists?(Path.join(evidence, "old.sarif"))
  end

  test "loop-waits-on-evidence: criterion 6 - with no server, or one that never answers, the verdict is the recipe's exit and the evidence is kept",
       %{tmp_dir: dir} do
    puts_to_test()

    # No server line at all.
    {project, evidence} = leaves_evidence(Path.join(dir, "none"), 1)

    {lone, log} =
      ExUnit.CaptureLog.with_log(fn -> Checkout.test(project, nil, "i1") end)

    assert log =~ "evidence not uploaded"
    assert File.exists?(Path.join(evidence, "exunit.sarif"))
    refute_received {:put, _url, _opts}

    # A server that goes without answering presign.
    {project, evidence} = leaves_evidence(Path.join(dir, "gone"), 1)
    server_line(false)

    {unanswered, log} =
      ExUnit.CaptureLog.with_log(fn -> Checkout.test(project, nil, "i1") end)

    assert_received {:presign, _payload}
    assert log =~ "evidence not uploaded"
    assert File.exists?(Path.join([evidence, "g1", "shot.png"]))
    refute_received {:push, "uploaded", _payload}

    assert lone["status"] == "failed"
    assert unanswered["status"] == lone["status"]
  end

  test "loop-waits-on-evidence: criterion 7 - promote pushes pushed with the branch and commit once the main copy is pushed",
       %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git.(dir, ["init", "--bare", remote])
    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "origin", remote])
    git.(main, ["commit", "--allow-empty", "-m", "first"])
    git.(main, ["worktree", "add", "-b", "story/w1", work])
    git.(work, ["commit", "--allow-empty", "-m", "work"])

    server_line(true)

    assert %{"status" => "promoted"} = Checkout.promote(work, %{main_copy: main})
    head = git.(main, ["rev-parse", "HEAD"])
    assert_receive {:push, "pushed", %{"branch" => "dev", "commit" => ^head}}, 1_000
  end

  test "the-ci-step-asks-the-server: the pushed said for a landing names the landing work's id",
       %{tmp_dir: dir} do
    git = fn cwd, args ->
      {out, 0} = System.cmd("git", args, cd: cwd, stderr_to_stdout: true)
      String.trim(out)
    end

    remote = Path.join(dir, "remote.git")
    main = Path.join(dir, "main")
    work = main <> "-w1"
    File.mkdir_p!(main)

    git.(dir, ["init", "--bare", remote])
    git.(main, ["init", "-b", "main"])
    git.(main, ["config", "user.name", "t"])
    git.(main, ["config", "user.email", "t@example.com"])
    git.(main, ["remote", "add", "origin", remote])
    git.(main, ["commit", "--allow-empty", "-m", "first"])
    git.(main, ["worktree", "add", "-b", "issue/w1", work])
    git.(work, ["commit", "--allow-empty", "-m", "work"])

    server_line(true)

    # Landed as the loop lands an issue: its promote step.
    assert %{"status" => "promoted"} =
             Workflow.Steps.perform("promote", %{"root" => work, "id" => "w1"}, %{main_copy: main})

    head = git.(main, ["rev-parse", "HEAD"])

    assert_receive {:push, "pushed", %{"branch" => "dev", "commit" => ^head, "work" => "w1"}},
                   1_000
  end
end
