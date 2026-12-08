defmodule Workflow.WorksAreServerRecordsTest do
  # Not async: the command a checkout runs, the agent, the manager, the server's
  # line and where works in flight are kept, are app-wide.
  use ExUnit.Case
  import ExUnit.CaptureLog

  @moduletag :tmp_dir

  alias Workflow.Checkout

  # The contract these build to: notes/works_contract.md.

  setup %{tmp_dir: dir} do
    Workflow.Tellings.quiet()
    on_exit(&Workflow.Tellings.quiet/0)

    was =
      for key <- [:cmd, :works_dir, :agents_run, :push, :server, :manager, :manager_run],
          do: {key, Application.get_env(:workflow, key)}

    # Git is real; `just` and agent-browser are never run, and pass.
    Application.put_env(:workflow, :cmd, fn
      command, _args, _opts when command in ["just", "agent-browser"] -> {"", 0}
      command, args, opts -> System.cmd(command, args, opts)
    end)

    Application.put_env(:workflow, :works_dir, Path.join(dir, "works"))
    # No such remote: promote merges into the main copy and pushes nothing.
    Application.put_env(:workflow, :push, %{"remote" => "nowhere", "branch" => "main"})
    Application.put_env(:workflow, :server, %{"url" => "ws://x", "project_id" => "p1"})

    Application.put_env(:workflow, :manager_run, fn _text, opts ->
      {:ok, %{text: "", messages: opts[:messages]}}
    end)

    on_exit(fn ->
      for {key, value} <- was do
        if value,
          do: Application.put_env(:workflow, key, value),
          else: Application.delete_env(:workflow, key)
      end
    end)

    main = Path.join(dir, "main")
    File.mkdir_p!(main)
    git(main, ~w(init -q -b main))
    git(main, ~w(config user.name t))
    git(main, ~w(config user.email t@example.com))
    commit(main, "fix.txt", "broken\n", "first")

    # The loop's own settings: how to run a work here, not what the work is.
    agent = %{"provider" => "claude-code"}

    Application.put_env(:workflow, :manager, %{
      "repo" => main,
      "agents" => %{"coder" => agent, "reviewer" => agent}
    })

    %{main: main}
  end

  defp git(dir, args) do
    {out, 0} = System.cmd("git", args, cd: dir, stderr_to_stdout: true)
    String.trim(out)
  end

  defp commit(dir, file, content, message) do
    File.write!(Path.join(dir, file), content)
    git(dir, ["add", file])
    git(dir, ["commit", "-q", "-m", message])
  end

  defp record(fields) do
    Map.merge(
      %{
        "id" => "i1",
        "kind" => "issue",
        "workflow" => "issue",
        "subject" => %{"text" => "The widget is broken. Fix it."},
        "status" => "queued",
        "step" => nil,
        "note" => nil,
        "claimed_by" => nil
      },
      fields
    )
  end

  # The server, stubbed: it holds the records, answers hand_in, claim and
  # claimed as notes/works_contract.md says, and updates a claimed record from
  # each report. Each message it is sent is told the test.
  # `shape` is how it answers a pull: `:work`, one record, as an older server
  # does; `:works`, every unclaimed one, as a newer one does.
  defp server(records, shape \\ :work) do
    test = self()
    records = Map.new(records, &{&1["id"], &1})

    pid =
      spawn_link(fn ->
        Process.put(:shape, shape)
        serve(test, records)
      end)

    Process.register(pid, Workflow.Server)
    pid
  end

  defp serve(test, records) do
    receive do
      {:"$gen_call", from, {:push, event, payload}} ->
        send(test, {:server, event, payload})
        {reply, records} = answer(event, payload, records)
        GenServer.reply(from, reply)
        serve(test, records)

      {:report, %{"work" => id} = report} ->
        send(test, {:server, "report", report})

        records =
          case records[id] do
            %{"claimed_by" => "" <> _} = record ->
              updated = %{
                record
                | "step" => report["step"],
                  "note" => report["note"],
                  "status" => report["work_status"]
              }

              send(test, {:updated, updated})
              Map.put(records, id, updated)

            _unclaimed ->
              records
          end

        serve(test, records)

      {:records, asker} ->
        send(asker, {:records, records})
        serve(test, records)
    end
  end

  defp answer("hand_in", %{"id" => id} = handed, records) do
    record = record(Map.take(handed, ["id", "kind", "workflow", "subject"]))
    {{:ok, %{"work" => record}}, Map.put(records, id, record)}
  end

  defp answer("claim", %{"work" => id}, records) do
    case records[id] do
      %{"claimed_by" => nil} = record ->
        record = %{record | "claimed_by" => "loop-p1"}
        {{:ok, %{"work" => record}}, Map.put(records, id, record)}

      _other ->
        {{:error, %{"reason" => "not yours"}}, records}
    end
  end

  defp answer("pull", payload, records), do: pull(Process.get(:shape), payload, records)

  defp answer("claimed", payload, records) do
    # As the server does: those the loop names stopped are stopped, then listed out.
    records =
      Map.new(records, fn {id, record} ->
        if id in (payload["stopped"] || []),
          do: {id, %{record | "status" => "stopped"}},
          else: {id, record}
      end)

    works =
      for {_id, %{"claimed_by" => "loop-p1", "status" => status} = record} <- records,
          status not in ["done", "stopped"],
          do: record

    {{:ok, %{"works" => works}}, records}
  end

  defp answer(_event, _payload, records), do: {{:error, %{"reason" => "unknown"}}, records}

  # Every unclaimed record is the puller's, from a newer server.
  defp pull(:works, _payload, records) do
    pulled =
      for {_id, %{"claimed_by" => nil} = record} <- records,
          do: %{record | "claimed_by" => "loop-p1", "status" => "running"}

    {{:ok, %{"works" => pulled}}, Map.merge(records, Map.new(pulled, &{&1["id"], &1}))}
  end

  # The top of the queue, the first unclaimed record, is the puller's.
  defp pull(:work, _payload, records) do
    case Enum.find(Map.values(records), &is_nil(&1["claimed_by"])) do
      nil ->
        {{:error, %{"reason" => "none"}}, records}

      record ->
        record = %{record | "claimed_by" => "loop-p1"}
        {{:ok, %{"work" => record}}, Map.put(records, record["id"], record)}
    end
  end

  defp records(server) do
    send(server, {:records, self()})
    assert_receive {:records, records}, 5_000
    records
  end

  defp updates(acc \\ []) do
    receive do
      {:updated, record} -> updates([record | acc])
    after
      300 -> Enum.reverse(acc)
    end
  end

  defp stop(main) do
    capture_log(fn ->
      Workflow.Run.cancel(%{"kind" => "issue", "id" => "i1", "repo" => main})
      Workflow.Settled.idle()
    end)
  end

  test "works-are-server-records: criterion 1 - a work is a record on the server before the loop sees it, and the loop claims that record rather than creating its own",
       %{main: main} do
    test = self()
    server = server([record(%{})])

    Application.put_env(:workflow, :agents_run, fn %{name: "fix"}, work ->
      send(test, {:fix_turn, work})
      Process.sleep(:infinity)
    end)

    # The server pushes the record it made at hand-in.
    capture_log(fn ->
      Workflow.Server.handle_message("loop:p1", "work", record(%{}), Slipstream.new_socket())
      assert_receive {:fix_turn, work}, 10_000
      # It runs on what the record says it works on.
      assert work["text"] == "The widget is broken. Fix it."
    end)

    # The loop claimed the server's record, and made none of its own.
    assert_received {:server, "claim", %{"work" => "i1"}}
    refute_received {:server, "hand_in", _}

    assert %{"i1" => %{"claimed_by" => "loop-p1", "step" => "fix", "status" => "running"}} =
             records(server)

    stop(main)
  end

  test "works-are-server-records: criterion 1 - a work handed in to the loop's manager is made a record on the server's queue first, and the loop pulls it",
       %{main: main} do
    test = self()
    server = server([])

    Application.put_env(:workflow, :agents_run, fn %{name: "fix"}, work ->
      send(test, {:fix_turn, work})
      Process.sleep(:infinity)
    end)

    hand_in =
      Enum.find(
        Workflow.Manager.tools(Workflow.Manager.configured()),
        &(&1.name == "hand_in")
      )

    capture_log(fn ->
      assert {:ok, said} =
               hand_in.execute.(
                 %{"kind" => "issue", "id" => "i1", "text" => "The widget is broken. Fix it."},
                 %{}
               )

      assert said =~ "i1: queued on the server"
      assert_receive {:fix_turn, _work}, 10_000
    end)

    # Made on the server, with what it works on, then pulled: in that order.
    assert_received {:server, "hand_in", %{"id" => "i1", "kind" => "issue"} = handed}
    assert handed["subject"]["text"] == "The widget is broken. Fix it."
    refute Map.has_key?(handed["subject"], "repo")
    assert_received {:server, "pull", %{}}

    assert %{"i1" => %{"claimed_by" => "loop-p1", "step" => "fix", "status" => "running"}} =
             records(server)

    stop(main)
  end

  test "works-are-server-records: criterion 1 - a loop whose line to the server is down still runs what is handed in to it, as before",
       %{main: main} do
    test = self()

    # A line that is up but not joined: Slipstream refuses every push.
    down =
      spawn_link(fn ->
        Stream.repeatedly(fn ->
          receive do
            {:"$gen_call", from, {:push, event, _payload}} ->
              send(test, {:server, event})
              GenServer.reply(from, {:error, :not_joined})
          end
        end)
        |> Stream.run()
      end)

    Process.register(down, Workflow.Server)

    Application.put_env(:workflow, :agents_run, fn %{name: "fix"}, work ->
      send(test, {:fix_turn, work})
      Process.sleep(:infinity)
    end)

    hand_in =
      Enum.find(
        Workflow.Manager.tools(Workflow.Manager.configured()),
        &(&1.name == "hand_in")
      )

    capture_log(fn ->
      assert {:ok, said} =
               hand_in.execute.(
                 %{"kind" => "issue", "id" => "i1", "text" => "The widget is broken. Fix it."},
                 %{}
               )

      assert said =~ "i1: on"
      assert_receive {:fix_turn, work}, 10_000
      assert work["text"] == "The widget is broken. Fix it."
    end)

    assert_received {:server, "hand_in"}
    stop(main)
  end

  test "works-are-server-records: criterion 2 - each step change the loop reports updates the claimed record on the server",
       %{main: main} do
    server = server([record(%{})])

    Application.put_env(:workflow, :agents_run, fn
      %{name: "fix"}, work ->
        commit(work["root"], "fix.txt", "fixed\n", "issue i1: the fix")
        {%{}, nil}

      %{name: "review"}, _work ->
        {%{"status" => "pass"}, nil}
    end)

    capture_log(fn ->
      Workflow.Server.handle_message("loop:p1", "work", record(%{}), Slipstream.new_socket())
      Workflow.Settled.idle()
    end)

    assert Checkout.landed?(main, "issue", "i1")

    # Every step it went through was written onto the record, in order.
    steps = updates() |> Enum.map(& &1["step"]) |> Enum.dedup()
    assert ["fix", "certify", "review", "promote", "ci"] = steps

    # The record shows where the work is now: landed, waiting on its ci event.
    assert %{"i1" => %{"step" => "ci", "status" => "parked"}} = records(server)

    stop(main)

    # Its last report, as it ends, is the record's last word too.
    assert %{"i1" => %{"status" => "stopped"}} = records(server)
  end

  test "works-are-server-records: criterion 3 - after a loop restart every claimed work resumes at the step its server record shows, with nothing lost",
       %{main: main} do
    test = self()

    # Before the restart: the work was claimed and its fix committed; the record
    # shows it at review. The loop's own works directory is gone.
    root = Checkout.root(main, "i1")
    git(main, ["worktree", "add", "-q", "-b", "issue/i1", root])
    commit(root, "fix.txt", "fixed\n", "issue i1: the fix")

    server =
      server([
        record(%{
          "claimed_by" => "loop-p1",
          "status" => "running",
          "step" => "review",
          "note" => "Review the fix."
        })
      ])

    refute File.exists?(Workflow.Run.works_dir())

    Application.put_env(:workflow, :agents_run, fn step, work ->
      send(test, {:ran, step.name, work})
      Process.sleep(:infinity)
    end)

    capture_log(fn ->
      # The loop starts: what it kept on disk is nothing, so that alone resumes none.
      assert Workflow.Run.resume() == :ok
      refute_received {:ran, _step, _work}

      # Its first join asks the server for the works it has claimed.
      assert Workflow.Works.recover() == :ok
      assert_receive {:ran, "review", work}, 10_000

      # Nothing lost: it is the record's work, run on the record's subject.
      assert %{"id" => "i1", "kind" => "issue"} = work
      assert work["text"] == "The widget is broken. Fix it."
    end)

    assert_received {:server, "claimed", _}
    assert %{"i1" => %{"step" => "review", "status" => "running"}} = records(server)

    stop(main)
  end

  # Issue 6dd7556b. Seen live: works stopped for good here stayed running on
  # the server, and were given a copy again at each restart.
  test "a restart names the works stopped for good to the server, and makes no copy for them",
       %{main: main} do
    test = self()
    Checkout.cancel(main, "i1")

    claimed = %{"claimed_by" => "loop-p1", "status" => "running", "step" => "fix"}
    server = server([record(claimed), record(Map.put(claimed, "id", "i2"))])

    Application.put_env(:workflow, :agents_run, fn _step, work ->
      send(test, {:ran, work["id"]})
      Process.sleep(:infinity)
    end)

    capture_log(fn ->
      assert Workflow.Works.recover() == :ok
      assert_receive {:ran, "i2"}, 10_000
    end)

    assert_received {:server, "claimed", %{"stopped" => ["i1"]}}
    refute_received {:ran, "i1"}
    refute File.dir?(Checkout.root(main, "i1"))
    assert %{"i1" => %{"status" => "stopped"}, "i2" => %{"status" => "running"}} = records(server)

    capture_log(fn ->
      Workflow.Run.cancel(%{"kind" => "issue", "id" => "i2", "repo" => main})
      Workflow.Settled.idle()
    end)
  end

  # Issues 1ffcabef and 08376f0b. Seen live: the loop claimed a pushed work it
  # would not run, and held the claim in silence: the record stayed running.
  test "a pushed work the loop will not run, stopped for good here, is reported stopped",
       %{main: main} do
    Checkout.cancel(main, "i1")
    server = server([record(%{})])

    capture_log(fn ->
      assert Workflow.Works.taken(record(%{})) == :ok
      assert_receive {:updated, %{"id" => "i1", "status" => "stopped"}}, 10_000
    end)

    assert %{"i1" => %{"status" => "stopped"}} = records(server)
    refute File.dir?(Checkout.root(main, "i1"))
    refute Enum.any?(Workflow.Run.story_works(), &(&1["id"] == "i1"))
  end

  # Issue 08376f0b. Seen live: specify works stopped for good under ids that
  # journeys were later queued with; the loop claimed a journey and ran nothing.
  test "a work stopped for good stops its own kind under that id, not another kind's",
       %{main: main} do
    test = self()

    capture_log(fn ->
      Workflow.Run.cancel(%{"kind" => "specify", "id" => "i1", "repo" => main})
    end)

    assert Checkout.cancelled?(main, "i1", "specify")
    refute Checkout.cancelled?(main, "i1", "issue")
    assert Checkout.cancelled(main) == ["i1"]

    server([record(%{})])

    Application.put_env(:workflow, :agents_run, fn _step, work ->
      send(test, {:ran, work["kind"], work["id"]})
      Process.sleep(:infinity)
    end)

    capture_log(fn ->
      assert Workflow.Works.taken(record(%{})) == :ok
      assert_receive {:ran, "issue", "i1"}, 10_000
    end)

    assert File.dir?(Checkout.root(main, "i1"))

    assert {:cancelled, nil} =
             Workflow.Run.start(%{"kind" => "specify", "id" => "i1", "repo" => main})

    stop(main)
  end

  # Issue 1231c2aa. The server can refuse an approval, but a build promotes on
  # the loop's own machine: its hold holds only if the loop obeys it.
  test "a work the server holds has its turn ended and is not promoted; released, it carries on and lands",
       %{main: main} do
    test = self()
    server = server([record(%{})])

    Application.put_env(:workflow, :agents_run, fn
      %{name: "fix"}, work ->
        send(test, {:fixing, self()})
        # Held on the first turn; the turn after the release makes the fix.
        if Application.get_env(:workflow, :released_in_test) do
          commit(work["root"], "fix.txt", "fixed\n", "issue i1: the fix")
          {%{}, nil}
        else
          Process.sleep(:infinity)
        end

      %{name: "review"}, _work ->
        {%{"status" => "pass"}, nil}
    end)

    on_exit(fn -> Application.delete_env(:workflow, :released_in_test) end)

    capture_log(fn ->
      Workflow.Server.handle_message("loop:p1", "work", record(%{}), Slipstream.new_socket())
      assert_receive {:fixing, turn}, 10_000
      ref = Process.monitor(turn)

      held = %{"status" => "held", "note" => "the story turned stub"}
      assert Workflow.Run.event("i1", "hold", held) == :ok

      # Its turn is ended, it is out of flight with its copy kept, and nothing landed.
      assert_receive {:DOWN, ^ref, :process, _pid, _reason}, 10_000
      refute Enum.any?(Workflow.Run.story_works(), &(&1["id"] == "i1"))
      assert File.dir?(Checkout.root(main, "i1"))
      refute Checkout.landed?(main, "issue", "i1")
      assert Checkout.held(main, "i1") == "held by the server: the story turned stub"
      Workflow.Settled.idle()
      refute Checkout.landed?(main, "issue", "i1")

      # The record is not told stopped: the server keeps it held.
      refute Enum.any?(updates(), &(&1["status"] == "stopped"))

      Application.put_env(:workflow, :released_in_test, true)
      assert Workflow.Run.event("i1", "hold", %{"status" => "released"}) == :ok
      Workflow.Settled.idle()
    end)

    assert Checkout.held(main, "i1") == nil
    assert Checkout.landed?(main, "issue", "i1")
    assert %{"i1" => %{"step" => "ci"}} = records(server)

    stop(main)
  end

  # John, 2026-12-05: "you should have queuing and direct execution on workflow".
  test "direct execution: a triage the server pushes as run starts at once with every slot taken, and holds none",
       %{main: main} do
    test = self()
    Application.put_env(:workflow, :manager, Map.put(Workflow.Manager.configured(), "cap", 1))

    triage =
      record(%{
        "id" => "triage-1",
        "kind" => "triage",
        "workflow" => "triage",
        "subject" => %{"text" => "Triage the incoming issues."},
        "direct" => true
      })

    server([record(%{"claimed_by" => "loop-p1", "status" => "running"}), triage])

    Application.put_env(:workflow, :agents_run, fn step, work ->
      send(test, {:ran, step.name, work})
      Process.sleep(:infinity)
    end)

    capture_log(fn ->
      # The one slot is taken by a build.
      assert Workflow.Works.recover() == :ok
      assert_receive {:ran, _step, %{"id" => "i1"}}, 10_000
      refute Workflow.Run.slot?()

      assert Workflow.Works.direct(triage) == :ok
      assert_receive {:ran, "triage", %{"id" => "triage-1"} = work}, 10_000
      assert work["text"] == "Triage the incoming issues."

      # Sent again (a second loop joined): the one running is left alone.
      assert Workflow.Works.direct(triage) == :ok
      refute_receive {:ran, "triage", _work}, 300
    end)

    assert_received {:server, "claim", %{"work" => "triage-1"}}
    refute_received {:server, "claim", %{"work" => "triage-1"}}

    # It holds no slot: only the build counts.
    assert Workflow.Run.running() == 1
    assert length(Workflow.Run.story_works()) == 2

    capture_log(fn ->
      Workflow.Run.cancel(%{"kind" => "triage", "id" => "triage-1", "repo" => main})
    end)

    stop(main)
  end

  test "a restart recovers no more claimed works than the machine has slots; the rest wait for one",
       %{main: main} do
    test = self()
    Application.put_env(:workflow, :manager, Map.put(Workflow.Manager.configured(), "cap", 1))

    server(
      for id <- ["i1", "i2"],
          do: record(%{"id" => id, "claimed_by" => "loop-p1", "status" => "running"})
    )

    Application.put_env(:workflow, :agents_run, fn step, work ->
      send(test, {:ran, step.name, work["id"]})
      Process.sleep(:infinity)
    end)

    capture_log(fn ->
      assert Workflow.Works.recover() == :ok
      assert_receive {:ran, _step, _first}, 10_000
      refute_receive {:ran, _step, _second}, 500
      assert_received {:server, "report", %{"work_status" => "queued"}}
    end)

    assert [waiting] = Path.wildcard(Path.join([Workflow.Run.works_dir(), "slot", "*.json"]))
    waiting_id = Path.basename(waiting, ".json")

    # A waiting work stopped leaves the slot queue and is reported stopped.
    capture_log(fn ->
      Workflow.Run.cancel(%{"kind" => "issue", "id" => waiting_id, "repo" => main})
    end)

    refute File.exists?(waiting)
    assert_received {:server, "report", %{"work" => ^waiting_id, "work_status" => "stopped"}}

    capture_log(fn ->
      for id <- ["i1", "i2"],
          do: Workflow.Run.cancel(%{"kind" => "issue", "id" => id, "repo" => main})

      Workflow.Settled.idle()
    end)
  end

  test "a pull tells the server what the loop has free, and runs every work a newer server hands out",
       %{main: main} do
    test = self()
    server(for(id <- ["i1", "i2"], do: record(%{"id" => id})), :works)

    Application.put_env(:workflow, :agents_run, fn step, work ->
      send(test, {:ran, step.name, work["id"]})
      Process.sleep(:infinity)
    end)

    capture_log(fn ->
      Workflow.Run.next_in_slot()
      assert_receive {:ran, _step, first}, 10_000
      assert_receive {:ran, _step, second}, 10_000
      assert Enum.sort([first, second]) == ["i1", "i2"]
    end)

    assert_received {:server, "pull",
                     %{"free" => %{"build" => 3, "product_manager" => 1, "architect" => 1}}}

    assert Workflow.Run.free()["build"] == 1

    capture_log(fn ->
      for id <- ["i1", "i2"],
          do: Workflow.Run.cancel(%{"kind" => "issue", "id" => id, "repo" => main})

      Workflow.Settled.idle()
    end)
  end

  # Seen live, 2026-12-07: a plan handed in again while main had not moved found
  # its own "promoted" at that tree and was done in 17 seconds, its agent unasked.
  test "a work pulled again at the tree an earlier run of it landed at is run from its first step",
       %{main: main} do
    test = self()
    # What the earlier run left: promoted, at the tree main is still at.
    Workflow.Checkout.record(main, "i1", "promote", %{"status" => "promoted"})
    server([record(%{"id" => "i1"})], :works)

    Application.put_env(:workflow, :agents_run, fn step, work ->
      send(test, {:ran, step.name, work["id"]})
      Process.sleep(:infinity)
    end)

    capture_log(fn ->
      Workflow.Run.next_in_slot()
      assert_receive {:ran, "fix", "i1"}, 10_000
    end)

    capture_log(fn ->
      Workflow.Run.cancel(%{"kind" => "issue", "id" => "i1", "repo" => main})
      Workflow.Settled.idle()
    end)
  end

  # Seen live, 2026-12-07: a replan handed in while the plan's last run waited
  # on ci ran as the old record said it: the old words, back at ci.
  test "a work handed in again while its record waits on ci is a run of its own, with its new words" do
    open = record(%{"id" => "plan-s1", "kind" => "plan", "workflow" => "plan", "step" => "ci"})
    open = %{open | "subject" => %{"text" => "Plan s1."}, "status" => "running"}

    pid =
      spawn(fn ->
        answer = fn
          "hand_in" -> {:error, %{"reason" => "plan-s1 is not finished"}}
          "claim" -> {:ok, %{"work" => open}}
        end

        for _ <- 1..2 do
          receive do
            {:"$gen_call", from, {:push, event, _payload}} ->
              GenServer.reply(from, answer.(event))
          end
        end
      end)

    Process.register(pid, Workflow.Server)

    assert {:ok, work} =
             Workflow.Works.hand_in(%{
               "kind" => "plan",
               "id" => "plan-s1",
               "story" => "s1",
               "text" => "Plan s1 again: stage shipped is deferred."
             })

    assert work["text"] == "Plan s1 again: stage shipped is deferred."
    assert work["pulled"] == true
    refute Map.has_key?(work, "turn")
  end

  # Seen live, 2026-12-07: a replan handed out under the name of a plan landed
  # the day before ran as that finished work, and the architect was never asked.
  test "a record the server holds open for a work that landed here is a run of its own; one that never landed is run as its record says",
       %{main: main} do
    git(main, ~w(checkout -q -b plan/plan-s1))
    commit(main, "plan.json", "{}\n", "the plan")
    git(main, ~w(checkout -q main))
    git(main, ~w(merge -q --no-ff -m merged plan/plan-s1))

    for {id, fresh} <- [{"plan-s1", true}, {"plan-s2", nil}] do
      open = record(%{"id" => id, "kind" => "plan", "workflow" => "plan", "step" => "plan"})
      open = %{open | "subject" => %{"text" => "The old words."}, "status" => "queued"}

      pid =
        spawn(fn ->
          answer = fn
            "hand_in" -> {:error, %{"reason" => "#{id} is not finished"}}
            "claim" -> {:ok, %{"work" => open}}
          end

          for _ <- 1..2 do
            receive do
              {:"$gen_call", from, {:push, event, _payload}} ->
                GenServer.reply(from, answer.(event))
            end
          end
        end)

      ref = Process.monitor(pid)
      Process.register(pid, Workflow.Server)

      assert {:ok, work} =
               Workflow.Works.hand_in(%{"kind" => "plan", "id" => id, "text" => "Plan it again."})

      assert_receive {:DOWN, ^ref, :process, _pid, _reason}

      assert work["pulled"] == fresh
      assert Map.has_key?(work, "turn") == is_nil(fresh)
    end
  end

  # Used 2026-12-07, when the server handed out work that was already done.
  test "pulls can be switched off for every project, or opened for one within caps", %{main: main} do
    test = self()
    server(for(id <- ["i1", "i2"], do: record(%{"id" => id})), :works)

    Application.put_env(:workflow, :agents_run, fn step, work ->
      send(test, {:ran, step.name, work["id"]})
      Process.sleep(:infinity)
    end)

    on_exit(fn ->
      Application.delete_env(:workflow, :pulls_off)
      Application.delete_env(:workflow, :pulls)
    end)

    Application.put_env(:workflow, :pulls_off, true)
    assert Workflow.Run.pulls() == :off
    capture_log(fn -> Workflow.Run.next_in_slot() end)
    assert Workflow.Server.call("pull", %{"free" => Workflow.Run.free()}) == {:error, :pulls_off}
    refute_received {:server, "pull", _}

    # Another project is named, this one is not: still off.
    Application.delete_env(:workflow, :pulls_off)
    Application.put_env(:workflow, :pulls, %{"other" => %{"build" => 1}})
    assert Workflow.Run.pulls() == :off
    capture_log(fn -> Workflow.Run.next_in_slot() end)
    refute_received {:server, "pull", _}

    # Open at one build, nothing for the architect or the product manager.
    Application.put_env(:workflow, :pulls, %{"top" => %{"build" => 1}})

    # The stand-in hands out both whatever it is told is free; both are let
    # start, so stopping them below finds none half-made.
    capture_log(fn ->
      Workflow.Run.next_in_slot()
      assert_receive {:ran, _step, _first}, 10_000
      assert_receive {:ran, _step, _second}, 10_000
    end)

    assert_received {:server, "pull",
                     %{"free" => %{"build" => 1, "product_manager" => 0, "architect" => 0}}}

    # One build runs: the cap is spent, and nothing is asked for.
    capture_log(fn -> Workflow.Run.next_in_slot() end)
    refute_received {:server, "pull", _}

    # Off again, so a freed slot pulls nothing while the works are stopped.
    Application.put_env(:workflow, :pulls_off, true)

    capture_log(fn ->
      for id <- ["i1", "i2"],
          do: Workflow.Run.cancel(%{"kind" => "issue", "id" => id, "repo" => main})

      Workflow.Settled.idle()
    end)

    refute_received {:server, "pull", _}
  end

  # The first commands after a pull fail, `times` of them, then run as usual.
  defp failing_cmd(times) do
    {:ok, failures} = Agent.start_link(fn -> times end)

    Application.put_env(:workflow, :cmd, fn
      command, _args, _opts when command in ["just", "agent-browser"] ->
        {"", 0}

      command, args, opts ->
        if Agent.get_and_update(failures, &{&1 > 0, max(&1 - 1, 0)}),
          do: raise("the disk went away"),
          else: System.cmd(command, args, opts)
    end)
  end

  # Seen live, 2026-12-07: a pulled work's start died and nothing ran it again.
  test "a pulled work whose start fails is started again", %{main: main} do
    test = self()
    failing_cmd(1)

    Application.put_env(:workflow, :agents_run, fn step, work ->
      send(test, {:ran, step.name, work["id"]})
      Process.sleep(:infinity)
    end)

    server([record(%{"id" => "i1"})], :works)

    log =
      capture_log(fn ->
        Workflow.Run.next_in_slot()
        assert_receive {:ran, _step, "i1"}, 10_000
      end)

    assert log =~ "[Workflow i1] not started after its pull"
    assert log =~ "the disk went away"

    capture_log(fn ->
      Workflow.Run.cancel(%{"kind" => "issue", "id" => "i1", "repo" => main})
      Workflow.Settled.idle()
    end)
  end

  test "a pulled work whose start fails twice is reported stopped and holds no slot" do
    test = self()
    failing_cmd(2)

    Application.put_env(:workflow, :agents_run, fn _step, work ->
      send(test, {:ran, work["id"]})
    end)

    server([record(%{"id" => "i2"})], :works)

    log =
      capture_log(fn ->
        Workflow.Run.next_in_slot()
        Workflow.Settled.idle()
      end)

    assert log =~ "[Workflow i2] not started after its pull (0 more tries)"
    refute_received {:ran, "i2"}
    refute Enum.any?(Workflow.Run.story_works(), &(&1["id"] == "i2"))
  end

  test "a parked work keeps its build slot in what a pull says is free" do
    dir = Workflow.Run.works_dir()
    File.mkdir_p!(dir)

    File.write!(
      Path.join(dir, "i9.json"),
      Jason.encode!(%{"id" => "i9", "kind" => "issue", "parked" => true})
    )

    assert Workflow.Run.running() == 0
    assert Workflow.Run.free()["build"] == 2
  end

  test "the product manager is not free while a turn of its own runs here; a groom's does not count",
       %{main: main} do
    test = self()

    direct = fn id, kind ->
      record(%{
        "id" => id,
        "kind" => kind,
        "workflow" => kind,
        "subject" => %{"text" => "Go."},
        "direct" => true
      })
    end

    server([direct.("triage-1", "triage"), direct.("groom-1", "groom")])

    Application.put_env(:workflow, :agents_run, fn _step, work ->
      send(test, {:free, work["id"], Workflow.Run.free()})
      Process.sleep(:infinity)
    end)

    capture_log(fn ->
      assert Workflow.Works.direct(direct.("groom-1", "groom")) == :ok
      assert_receive {:free, "groom-1", %{"product_manager" => 1}}, 10_000

      assert Workflow.Works.direct(direct.("triage-1", "triage")) == :ok
      assert_receive {:free, "triage-1", %{"product_manager" => 0, "architect" => 1}}, 10_000

      for {id, kind} <- [{"triage-1", "triage"}, {"groom-1", "groom"}],
          do: Workflow.Run.cancel(%{"kind" => kind, "id" => id, "repo" => main})

      Workflow.Settled.idle()
    end)

    assert Workflow.Run.free()["product_manager"] == 1
  end
end
