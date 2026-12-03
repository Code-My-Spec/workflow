defmodule Workflow.ProjectsTest do
  use ExUnit.Case, async: true

  alias Workflow.Projects
  alias Workflow.Projects.Launcher

  defp repo(dir, name) do
    repo = Path.join(dir, name)
    File.mkdir_p!(repo)
    {_, 0} = System.cmd("git", ["init", "-q", repo])
    repo
  end

  @tag :tmp_dir
  test "add writes a project's own config, named after its repository", %{tmp_dir: dir} do
    repo = repo(dir, "shop")
    projects = Path.join(dir, "projects")

    assert {:ok, said} =
             Projects.add(
               ["--server", "wss://example.com/socket/websocket", "--project", "p1"],
               repo,
               projects
             )

    assert said =~ "starts on shop by itself"
    assert [{"shop", home}] = Projects.list(projects)
    config = home |> Path.join("config.json") |> File.read!() |> Jason.decode!()
    assert config["manager"]["repo"] == repo
    assert config["server"]["project_id"] == "p1"

    # A second project beside it, by its own name; the first is left as it is.
    other = repo(dir, "blog")

    assert {:ok, _} =
             Projects.add(
               [
                 "--repo",
                 other,
                 "--name",
                 "writing",
                 "--server",
                 "wss://example.com/socket/websocket"
               ] ++
                 ["--project", "p2"],
               dir,
               projects
             )

    assert ["shop", "writing"] = for({name, _} <- Projects.list(projects), do: name)
    assert [%{"url" => "wss://example.com/socket/websocket"}] = Projects.servers(projects)

    assert {:error, why} = Projects.add([], repo, projects)
    assert why =~ "already exists"
    assert {:error, why} = Projects.add(["--name", "../x"], repo, projects)
    assert why =~ "--name"
  end

  @tag :tmp_dir
  test "the launcher runs a loop per project, in its folder, and stops it with the project",
       %{tmp_dir: dir} do
    projects = Path.join(dir, "projects")
    for name <- ["one", "two"], do: File.mkdir_p!(Path.join(projects, name))
    File.write!(Path.join([projects, "one", "config.json"]), "{}")

    # Stands in for the loop: says where it runs, then holds a pipe open until it is ended.
    script = Path.join(dir, "loop.sh")

    File.write!(script, """
    #!/bin/sh
    echo "home=$WORKFLOW_HOME port=$WORKFLOW_PORT child=$WORKFLOW_CHILD node=$RELEASE_NODE"
    exec sleep 600 9>"$WORKFLOW_HOME/alive"
    """)

    File.chmod!(script, 0o755)
    test = self()

    launcher =
      start_supervised!(
        {Launcher,
         dir: projects, command: {script, []}, every: nil, say: &send(test, {:said, &1})}
      )

    # `cat` ends when the loop holding the pipe's other end has ended.
    alive = fn name ->
      pipe = Path.join([projects, name, "alive"])
      {_, 0} = System.cmd("mkfifo", [pipe])
      Port.open({:spawn_executable, System.find_executable("cat")}, [:exit_status, args: [pipe]])
    end

    one = alive.("one")
    assert Launcher.look(launcher) == ["one"]
    assert_receive {:said, "[one] home=" <> said}, 5_000
    assert said =~ Path.join(projects, "one") <> " port="
    assert said =~ "child=1 node=workflow_one"

    # A project added while it runs is started at the next look; nothing starts twice.
    File.write!(Path.join([projects, "two", "config.json"]), "{}")
    two = alive.("two")
    assert Launcher.look(launcher) == ["one", "two"]
    assert_receive {:said, "[two] home=" <> _}, 5_000
    assert Launcher.look(launcher) == ["one", "two"]
    refute_receive {:said, _}, 100

    # A project taken away has its loop ended.
    File.rm!(Path.join([projects, "one", "config.json"]))
    assert Launcher.look(launcher) == ["two"]
    assert_receive {^one, {:exit_status, _}}, 5_000

    # The loops end with the service.
    stop_supervised!(Launcher)
    assert_receive {^two, {:exit_status, _}}, 5_000
  end
end
