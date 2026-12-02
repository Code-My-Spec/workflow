# The deploy tools' reporting. tools/deploy/kamal/{apply,probe} call
# `Devops.Deploy.run/2`. They hold no deploy logic: the server runs its own
# deploy step (pull the ghcr image, migrate, health, swap, record).
#
#   apply <environment> [<commit> | commit=<sha>]
#   probe <environment> [<commit> | commit=<sha>]
#
# With no commit on the line, the checkout's HEAD.
#
# apply POSTs /api/devops/deploy/apply, gets a job id back at once, and polls
# GET /api/devops/deploy/jobs/<id> until the job is done or failed. probe
# POSTs /api/devops/deploy/serves and passes only when the environment serves
# exactly the expected commit and is healthy.
#
# Events, one JSON object per line: start, job, poll, serving, then pass or
# fail. The last event of a pass carries `facts`: `{"commit": <the commit
# served>, "environment": ...}` (probe adds "version"). Exit 0 pass, 1 fail,
# 2 usage.

Code.require_file("server_call.exs", __DIR__)

defmodule Devops.Deploy do
  @moduledoc false

  alias Devops.ServerCall

  @poll_ms 2_000
  # Thirty minutes of polls: past it the script stops waiting, the job does not.
  @max_polls 900

  def run(action, argv) do
    tool = "deploy/kamal/#{action}"

    with {:ok, environment, settings} <- ServerCall.args(argv),
         commit when is_binary(commit) and commit != "" <- commit(settings) do
      ServerCall.emit("start", %{"tool" => tool, "environment" => environment, "commit" => commit})
      call(action, tool, environment, commit)
    else
      _ ->
        ServerCall.finish(:usage, %{
          "tool" => tool,
          "message" => "usage: #{action} <environment> <commit>"
        })
    end
  end

  # The commit to deploy, or expected served: the line's own `commit=` (or a
  # bare word) first; else HEAD of the checkout the run is in.
  defp commit(settings) do
    settings["commit"] || List.first(settings["words"]) || head()
  end

  defp head do
    case System.cmd("git", ["rev-parse", "HEAD"], stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      _ -> nil
    end
  rescue
    ErlangError -> nil
  end

  defp call(:apply, tool, environment, commit) do
    body = %{"environment" => environment, "commit" => commit}

    case ServerCall.post("/api/devops/deploy/apply", body) do
      {:ok, %{"job" => job} = data} ->
        ServerCall.emit("job", %{
          "tool" => tool,
          "environment" => environment,
          "job" => job,
          "message" => data["message"]
        })

        check(tool, environment, commit, job, 0)

      {:ok, other} ->
        fail(tool, environment, "the deploy call returned no job: #{JSON.encode!(other)}")

      {:error, text} ->
        fail(tool, environment, text)
    end
  end

  defp call(:probe, tool, environment, commit) do
    case ServerCall.post("/api/devops/deploy/serves", %{"environment" => environment}) do
      {:ok, data} -> judge(tool, environment, commit, data)
      {:error, text} -> fail(tool, environment, text)
    end
  end

  defp check(tool, environment, _commit, job, @max_polls),
    do: fail(tool, environment, "job #{job} still running after #{@max_polls} polls")

  defp check(tool, environment, commit, job, n) do
    case ServerCall.get("/api/devops/deploy/jobs/#{job}") do
      {:ok, %{"state" => "done", "result" => result}} ->
        deployed(tool, environment, commit, result)

      {:ok, %{"state" => "failed"} = data} ->
        fail(tool, environment, data["error"] || "job #{job} failed")

      {:ok, %{"state" => state}} ->
        ServerCall.emit("poll", %{"tool" => tool, "job" => job, "state" => state})
        Process.sleep(@poll_ms)
        check(tool, environment, commit, job, n + 1)

      {:ok, other} ->
        fail(tool, environment, "job #{job} answered #{JSON.encode!(other)}")

      {:error, text} ->
        fail(tool, environment, text)
    end
  end

  defp deployed(tool, environment, commit, %{"commit" => commit} = result) do
    ServerCall.finish(
      :pass,
      tool
      |> base(environment, result["message"] || "#{environment} deployed at #{commit}")
      |> Map.put("facts", %{"commit" => commit, "environment" => environment})
    )
  end

  defp deployed(tool, environment, commit, result) do
    fail(
      tool,
      environment,
      "the deploy finished at #{inspect(result["commit"])}, not the requested #{commit}"
    )
  end

  defp judge(tool, environment, expected, data) do
    ServerCall.emit("serving", %{
      "tool" => tool,
      "environment" => environment,
      "commit" => data["commit"],
      "version" => data["version"],
      "healthy" => data["healthy"],
      "status" => data["status"]
    })

    cond do
      data["commit"] != expected ->
        fail(
          tool,
          environment,
          "#{environment} serves #{data["commit"] || "no recorded commit"}, not #{expected}" <>
            server_words(data)
        )

      data["healthy"] != true ->
        fail(tool, environment, data["message"] || "#{environment} is not healthy")

      true ->
        ServerCall.finish(
          :pass,
          tool
          |> base(environment, data["message"] || "#{environment} serves #{expected} and is healthy")
          |> Map.put("facts", %{
            "commit" => expected,
            "environment" => environment,
            "version" => data["version"]
          })
        )
    end
  end

  defp server_words(%{"message" => message}) when is_binary(message) and message != "",
    do: " (#{message})"

  defp server_words(_data), do: ""

  defp fail(tool, environment, message),
    do: ServerCall.finish(:fail, base(tool, environment, message))

  defp base(tool, environment, message),
    do: %{"tool" => tool, "environment" => environment, "message" => message}
end
