# Resolves a project's devops.yml to the plugin's tool scripts, before anything
# runs.
#
#   elixir resolve.exs <path/to/devops.yml>
#
# devops.yml is read as lines, one step a line, in order:
#
#   <environment>: <concept> <provider> [setting ...]
#
# (a leading "- " is allowed, so the file can also be a YAML list; blank lines
# and lines starting with # are skipped). A line resolves when both
# tools/<concept>/<provider>/apply and tools/<concept>/<provider>/probe exist
# beside this bin/ directory: the directory is the list of tools.
#
# Each `step` event carries an `id` (`<environment>/<concept>/<provider>`) the
# loop tags that step's script lines with.
#
# Every line resolves: one `step` event per line, in file order, then `pass`;
# exit 0. Any line does not: one `refused` event per such line, naming it, then
# `fail`; exit 1, and no `step` event is printed, so nothing can be run from a
# half-resolved file. A missing or unreadable file: `fail`, exit 2.
#
# Events are one JSON object per line, as the tool scripts write them.

defmodule Devops.Resolve do
  @moduledoc false

  @root Path.expand("..", __DIR__)

  def main([path]) do
    case File.read(path) do
      {:ok, text} -> text |> lines() |> Enum.map(&resolve/1) |> report()
      {:error, reason} -> finish("fail", %{"message" => "cannot read #{path}: #{reason}"}, 2)
    end
  end

  def main(_), do: finish("fail", %{"message" => "usage: resolve.exs <devops.yml>"}, 2)

  defp lines(text) do
    text
    |> String.split(~r/\r?\n/)
    |> Enum.with_index(1)
    |> Enum.map(fn {line, number} -> {number, String.trim(line)} end)
    |> Enum.reject(fn {_number, line} -> line == "" or String.starts_with?(line, "#") end)
  end

  defp resolve({number, line}) do
    text = line |> String.replace_prefix("- ", "") |> String.trim()

    with [environment, step] <- String.split(text, ":", parts: 2),
         environment = String.trim(environment),
         true <- environment != "",
         [concept, provider | settings] <- String.split(step) do
      dir = Path.join(["tools", concept, provider])
      scripts = %{"apply" => Path.join(dir, "apply"), "probe" => Path.join(dir, "probe")}

      missing =
        for {_, script} <- scripts, not File.regular?(Path.join(@root, script)), do: script

      if missing == [] do
        {:step,
         Map.merge(scripts, %{
           "id" => "#{environment}/#{concept}/#{provider}",
           "line" => number,
           "text" => line,
           "environment" => environment,
           "concept" => concept,
           "provider" => provider,
           "settings" => settings
         })}
      else
        {:refused,
         %{
           "line" => number,
           "text" => line,
           "message" =>
             "line #{number} `#{line}` names #{concept} #{provider}, which has no script: " <>
               Enum.join(Enum.sort(missing), ", ")
         }}
      end
    else
      _ ->
        {:refused,
         %{
           "line" => number,
           "text" => line,
           "message" =>
             "line #{number} `#{line}` is not `<environment>: <concept> <provider> [setting ...]`"
         }}
    end
  end

  defp report(resolved) do
    case for({:refused, fields} <- resolved, do: fields) do
      [] ->
        for {:step, fields} <- resolved, do: emit("step", fields)
        finish("pass", %{"root" => @root, "steps" => length(resolved)}, 0)

      refused ->
        Enum.each(refused, &emit("refused", &1))

        finish(
          "fail",
          %{"message" => "refused: " <> Enum.map_join(refused, "; ", & &1["message"])},
          1
        )
    end
  end

  defp emit(event, fields), do: fields |> Map.put("event", event) |> JSON.encode!() |> IO.puts()

  defp finish(event, fields, code) do
    emit(event, fields)
    System.halt(code)
  end
end

Devops.Resolve.main(System.argv())
