defmodule Workflow.AHeldWorkHandedInAgainResumesTest do
  # Not async: the server's name and the works folder are the application's.
  use ExUnit.Case

  import ExUnit.CaptureLog

  @moduletag :tmp_dir

  @work %{"kind" => "journey", "id" => "j1", "title" => "A journey"}
  @held %{
    "id" => "j1",
    "kind" => "journey",
    "subject" => %{"title" => "A journey"},
    "step" => "work",
    "note" => "why"
  }

  setup %{tmp_dir: dir} do
    was = Application.get_env(:workflow, :works_dir)
    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))

    on_exit(fn ->
      if was,
        do: Application.put_env(:workflow, :works_dir, was),
        else: Application.delete_env(:workflow, :works_dir)
    end)
  end

  # The server, stubbed: it refuses the hand-in of an unfinished work, and
  # answers a claim with `claim`.
  defp server(claim) do
    pid = spawn_link(fn -> serve(claim) end)
    Process.register(pid, Workflow.Server)
  end

  defp serve(claim) do
    receive do
      {:"$gen_call", from, {:push, "hand_in", _work}} ->
        GenServer.reply(
          from,
          {:error, %{"reason" => "id j1 is already handed in and not finished"}}
        )

      {:"$gen_call", from, {:push, "claim", %{"work" => "j1"}}} ->
        GenServer.reply(from, claim)
    end

    serve(claim)
  end

  test "a held work handed in again runs on the record the loop already holds, at its step" do
    server({:ok, %{"work" => @held}})

    assert {:ok, %{"id" => "j1", "turn" => %{"step" => "work", "note" => "why"}}} =
             Workflow.Works.hand_in(@work)
  end

  test "a work the loop is running, or another loop holds, is still refused", %{tmp_dir: dir} do
    server({:error, %{"reason" => "work j1 is claimed by another loop"}})

    capture_log(fn ->
      assert {:error, %{"reason" => "id j1 is already handed in" <> _}} =
               Workflow.Works.hand_in(@work)
    end)

    Process.unregister(Workflow.Server)
    server({:ok, %{"work" => @held}})
    File.mkdir_p!(Path.join(dir, "works"))
    File.write!(Path.join([dir, "works", "j1.json"]), Jason.encode!(@work))

    capture_log(fn ->
      assert {:error, %{"reason" => "id j1 is already handed in" <> _}} =
               Workflow.Works.hand_in(@work)
    end)
  end
end
