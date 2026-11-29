defmodule Workflow.AJourneysLandingSaysItsDemoWasApprovedTest do
  # Not async: the push settings are the application's.
  use ExUnit.Case

  @moduletag :tmp_dir

  defp git!(cd, args) do
    {out, 0} = System.cmd("git", args, cd: cd, stderr_to_stdout: true)
    out
  end

  test "a journey's landing merge carries Demo-Approved; a story's carries none", %{
    tmp_dir: dir
  } do
    main = Path.join(dir, "main")
    File.mkdir_p!(main)

    for args <- [
          ~w(init -q -b main),
          ~w(config user.email test@example.com),
          ~w(config user.name Test),
          ~w(commit -q --allow-empty -m initial)
        ],
        do: git!(main, args)

    was = Application.get_env(:workflow, :push)
    Application.put_env(:workflow, :push, %{"remote" => "nowhere", "branch" => "main"})

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :push, was),
        else: Application.delete_env(:workflow, :push)
    end)

    approved = fn ->
      git!(main, ["log", "--format=%(trailers:key=Demo-Approved,valueonly)"])
    end

    for {kind, id} <- [{"story", "s1"}, {"journey", "j1"}] do
      copy = Path.join(dir, id)
      git!(main, ["worktree", "add", "-q", "-b", "#{kind}/#{id}", copy])
      git!(copy, ["commit", "-q", "--allow-empty", "-m", "work on #{id}"])

      module = if kind == "journey", do: Workflow.Journey, else: Workflow.Parts
      module.perform("promote", %{"root" => copy, "id" => id}, %{main_copy: main})

      assert String.split(approved.()) == if(kind == "journey", do: ["j1"], else: [])
    end
  end
end
