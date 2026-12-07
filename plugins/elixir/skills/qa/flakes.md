# Rooting out flaky tests

A flaky test passes and fails on the same code. In the loop a flake fails
`run`, `certify` or the landed commit's `ci` and sends the work back with a note
about code that is not wrong. Treat a flake as a bug with a cause, find the
cause, and prove the fix.

## What counts as a flake

- **Confirmed:** the same test passed at the same commit (or the same tree) in another run.
- **Suspect:** the same test failed in several unrelated works. A test that fails only beside other suites is still a flake.
- **Not a flake:** the failure follows the change. A test the change really broke is a defect; fix it as one.

Read the failure first. A timeout, `{:error, :busy}`, a missing file or a DB
ownership error points at timing or isolation; an assertion on a value the
change touched usually points at the change.

## Reproduce before fixing

A fix you never saw fail proves nothing. Make it fail on demand, then make it
pass the same way.

1. **Alone, repeated.** `mix test path/to/test.exs --repeat-until-failure 50`. A test that fails here has a race inside itself.
2. **Starve the BEAM, not the machine.** Most flakes are races inside the VM: an async task, a GenServer reply, a LiveView `assign_async`. Run the test on one scheduler so those orderings come up: `MIX_ENV=test mix compile && ELIXIR_ERL_OPTIONS="+S 1:1" nice -n 10 mix test path/to/test.exs --repeat-until-failure 50`. Compile first, because compiling on one scheduler is very slow.
3. **Never load the host** with CPU burners, because every other work's test runs share the machine and you cannot see when one is running.
4. **Beside its neighbours.** A test that fails only in the full suite shares state with another test: run its directory, then the suites around it, and look for what they share.

If nothing reproduces it, read the code for the race instead of forcing it.

## Fix the cause, not the wait

Raising a timeout makes the flake rarer and slower; it is never the fix. Wait
on the event that makes the assertion true.

| Symptom | Usual cause | Fix |
|---|---|---|
| `expected async processes to finish within 100ms` | The LiveView started async work the test does not await | Monitor `Phoenix.LiveView.Channel.async_pids/1` and wait for each to exit before rendering |
| `{:error, :busy}` sending to a process | Something else started a turn first | Wait for the process to be idle before arranging the scenario |
| A status read once after an async change is stale | The UI follows the change asynchronously | Put the read inside the same wait as the change it follows |
| A poll gives up after a fixed number of tries | The budget is shorter than the work on a loaded machine | Wait on the task that writes the state: monitor it and receive `:DOWN` |
| `DBConnection.OwnershipError`, `owner exited` | Fire-and-forget work still running at teardown | Drain the tasks the test started before the sandbox owner stops |
| Passes alone, fails in the suite | Shared global state: an unscoped `update_all`, a machine-wide name | Scope the write to the test's own rows; make names unique per OS process |
| `could not write to file` | The disk is full | Not a flake: free the disk and find what is leaking temp files |

## Prove both arms

Before you end your turn on a flake fix, show it fails on the old code and
passes on the new one, under the same conditions. Commit the fix, then:

```
git checkout HEAD~1 -- path/to/test.exs && ELIXIR_ERL_OPTIONS="+S 1:1" mix test path/to/test.exs --repeat-until-failure 50
git checkout HEAD -- path/to/test.exs && ELIXIR_ERL_OPTIONS="+S 1:1" mix test path/to/test.exs --repeat-until-failure 50
```

The first fails and the second passes. End with the file as committed, because
the loop runs nothing on a dirty tree. When the old code will not fail even
starved, say so in the commit message and name the race you read in the code,
because a reproduction you did not see is a guess.

## Keep tests from causing flakes

- **Assert on counts, never on duration,** because a test that times its subject fails on a loaded machine. Count queries, rows or calls, and compare two sizes rather than pinning a number.
- **No `Process.sleep` to wait for something,** because a sleep is a guess at a duration: wait on the thing.
- **Clean up after yourself** with `@tag :tmp_dir` or `on_exit`, because leaked temp files fill the disk and a full disk fails every later run at random.
- **Make shared names unique** per OS process (`System.pid()`), because several works' suites run on one machine at once.
