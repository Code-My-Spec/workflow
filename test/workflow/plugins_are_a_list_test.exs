defmodule Workflow.PluginsAreAListTest do
  # Not async: the plugins are the whole application's.
  use ExUnit.Case

  @moduletag :tmp_dir

  alias Workflow.Plugin

  defp plugin(root, name, files \\ %{}) do
    dir = Path.join(root, name)
    File.mkdir_p!(Path.join(dir, ".claude-plugin"))
    File.write!(Path.join(dir, ".claude-plugin/plugin.json"), Jason.encode!(%{name: name}))

    for {path, body} <- files do
      File.mkdir_p!(Path.dirname(Path.join(dir, path)))
      File.write!(Path.join(dir, path), body)
    end

    dir
  end

  defp use_plugins(dirs) do
    Application.put_env(:workflow, :plugin, dirs)

    on_exit(fn ->
      Application.delete_env(:workflow, :plugin)
      Application.delete_env(:workflow, :plugins_dir)
      Plugin.tell(nil)
    end)
  end

  @skill "---\nname: coder\ndescription: Coder work.\n---\n"

  test "each role gets its folder from every plugin that has one, in order", %{tmp_dir: tmp} do
    core = plugin(tmp, "core", %{"skills/coder/SKILL.md" => @skill})
    elixir = plugin(tmp, "elixir", %{"skills/qa/SKILL.md" => @skill})
    ash = plugin(tmp, "ash", %{"skills/coder/SKILL.md" => @skill})
    use_plugins([core, elixir, ash])

    assert Plugin.skills(:coder) == [
             Path.join(core, "skills/coder"),
             Path.join(ash, "skills/coder")
           ]

    assert Plugin.skills(:qa) == [Path.join(elixir, "skills/qa")]
  end

  test "guards are every plugin's, each once", %{tmp_dir: tmp} do
    elixir = plugin(tmp, "elixir", %{"guards" => "# base\nmix.exs\ntest/support\n"})
    ash = plugin(tmp, "ash", %{"guards" => "mix.exs\n*_policy.ex\n"})
    use_plugins([elixir, ash])

    assert Plugin.guards() == {["mix.exs", "test/support"], ["_policy.ex"]}
  end

  test "recipes and shells are given each plugin by name", %{tmp_dir: tmp} do
    core = plugin(tmp, "core")
    web = plugin(tmp, "phoenix-web")
    use_plugins([core, web])

    assert Plugin.env() == [
             {"CODEMYSPEC_PLUGIN", core},
             {"CODEMYSPEC_PLUGINS", core <> ":" <> web},
             {"CODEMYSPEC_PLUGIN_CORE", core},
             {"CODEMYSPEC_PLUGIN_PHOENIX_WEB", web}
           ]
  end

  test "a later plugin's workflow of the same name wins", %{tmp_dir: tmp} do
    step = fn brief ->
      Jason.encode!(%{
        steps: [%{name: "fix", actor: "coder", agent: %{tools: ["read"], brief: brief}}]
      })
    end

    core = plugin(tmp, "core", %{"workflows/tidy.json" => step.("core's")})
    ash = plugin(tmp, "ash", %{"workflows/tidy.json" => step.("ash's")})
    use_plugins([core, ash])

    assert "tidy" in Workflow.Workflows.names()
    assert {:ok, %{steps: [%{agent: %{brief: "ash's"}}]}} = Workflow.Workflows.load("tidy")
  end

  test "the config file's plugins are folders or packaged names", %{tmp_dir: tmp} do
    packaged = Path.join(tmp, "packaged")
    core = plugin(packaged, "core")
    mine = plugin(tmp, "mine")
    Application.put_env(:workflow, :plugins_dir, packaged)
    on_exit(fn -> Application.delete_env(:workflow, :plugins_dir) end)

    assert Plugin.check_all(["core", "mine"], tmp) == {:ok, [core, mine]}
    assert {:error, "plugin nope names no folder"} = Plugin.check_all(["core", "nope"], tmp)
    assert {:error, _} = Plugin.check_all("core", tmp)
  end

  test "the server's names win over the config file's, and an unknown one changes nothing",
       %{tmp_dir: tmp} do
    packaged = Path.join(tmp, "packaged")
    core = plugin(packaged, "core")
    ash = plugin(packaged, "ash")
    mine = plugin(tmp, "mine")
    Application.put_env(:workflow, :plugins_dir, packaged)
    use_plugins(mine)

    assert Plugin.dirs() == [mine]
    assert {:error, why} = Plugin.tell(["core", "rust"])
    assert why =~ "rust"
    assert Plugin.dirs() == [mine]

    assert :ok = Plugin.tell(["core", "ash"])
    assert Plugin.dirs() == [core, ash]

    assert :ok = Plugin.tell(nil)
    assert Plugin.dirs() == [mine]
  end

  test "a plugin the server names comes from the project's own folder of that name, before the packaged one",
       %{tmp_dir: tmp} do
    packaged = Path.join(tmp, "packaged")
    plugin(packaged, "core")
    ash = plugin(packaged, "ash")
    own_core = plugin(Path.join(tmp, "repo"), "core")
    Application.put_env(:workflow, :plugins_dir, packaged)
    use_plugins([own_core])

    assert :ok = Plugin.tell(["core", "ash"])
    assert Plugin.dirs() == [own_core, ash]
  end

  test "tests are where the plugins say, and under test with none saying", %{tmp_dir: tmp} do
    use_plugins([plugin(tmp, "core")])
    assert Plugin.tests() == ["test"]

    use_plugins([
      plugin(tmp, "core"),
      plugin(tmp, "go", %{"tests" => "# beside the code\n.\ne2e\n"})
    ])

    assert Plugin.tests() == [".", "e2e"]
  end

  test "a plugin's check for a kind of work runs after certify and its red output fails the step",
       %{tmp_dir: tmp} do
    core = plugin(tmp, "core")

    web =
      plugin(tmp, "web", %{
        "checks/page-design" => "echo \"$WORKFLOW_MAIN in $(basename \"$PWD\")\"; exit 1\n"
      })

    use_plugins([core, web])
    root = Path.join(tmp, "copy")
    File.mkdir_p!(root)
    passed = %{"status" => "passed", "dir" => "x"}

    assert Plugin.checks("page-design") == [Path.join(web, "checks/page-design")]
    assert Plugin.checks("story") == []
    assert Plugin.checks("../x") == []

    assert Workflow.Checkout.checks(root, nil, "main", "story", passed) == passed

    assert %{"status" => "failed", "note" => note, "dir" => "x"} =
             Workflow.Checkout.checks(root, nil, "main", "page-design", passed)

    assert note =~ "main in copy"
  end

  test "a check is told which work it is run for, and a story's certify runs it", %{tmp_dir: tmp} do
    core = plugin(tmp, "core", %{"checks/story" => "echo \"work $WORKFLOW_WORK\"; exit 1\n"})
    use_plugins([core])
    root = Path.join(tmp, "copy")
    File.mkdir_p!(root)
    passed = %{"status" => "passed", "dir" => "x"}

    assert %{"status" => "failed", "note" => note} =
             Workflow.Checkout.checks(root, nil, "main", "story", passed, "s1")

    assert note =~ "work s1"
  end

  # Seen live, 2026-12-06: with main red, two plans were sent back nine times by
  # the project's own certify, for a failure the architect could not fix.
  test "the architect's works are certified by the plugins' checks alone, not the project's certify",
       %{tmp_dir: tmp} do
    core =
      plugin(tmp, "core", %{
        "checks/plan" => "echo \"plan check for $WORKFLOW_WORK\"; exit 1\n",
        "checks/survey" => "exit 0\n"
      })

    use_plugins([core])
    root = Path.join(tmp, "copy")
    File.mkdir_p!(root)
    # A project whose certify could only fail: it is never run.
    File.write!(Path.join(root, "justfile"), "certify dir:\n    exit 9\n")
    snapshot = %{main: "main", head: "h", commits: 1, results: %{}}

    assert %{"status" => "failed", "note" => note} =
             Workflow.Steps.perform(
               "certify",
               %{"root" => root, "kind" => "plan", "id" => "plan-s1"},
               snapshot
             )

    assert note =~ "plan check for plan-s1"

    assert %{"status" => "passed"} =
             Workflow.Steps.perform(
               "certify",
               %{"root" => root, "kind" => "survey", "id" => "survey"},
               snapshot
             )
  end
end
