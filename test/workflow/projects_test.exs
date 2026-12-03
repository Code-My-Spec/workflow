defmodule Workflow.ProjectsTest do
  use ExUnit.Case, async: true

  alias Workflow.Projects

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
end
