defmodule Workflow.ManagerEval do
  @moduledoc """
  One recorded moment of the project manager, played again: the turns before it
  as they happened, the message it was sent, and the manager's own brief and
  tools as the loop runs them now. Nothing is done: each tool answers what the
  record answered, or says it was not run. A run writes what the manager called
  and said (`mix workflow.manager_eval`).

  A case is one line of JSON: `id`, `prefix` (earlier turns, each `in`, `steps`
  and `out`), `input`, and `recorded` (the `steps` and `reply` of the turn as it
  happened). A step is a call (`call`, `args`, `id`) or its `result`.

  Past the first call the record does not answer, the run has left the record:
  it is marked `diverged`, and only what came before is worth scoring.
  """

  alias Alloy.Message
  alias Workflow.Manager

  @model "claude-opus-5-5"
  @landing "\nThe landing target: work lands in /repo, on the branch main.\n"

  @doc "Plays one case and answers what the manager called and said."
  @spec run(map(), keyword()) :: map()
  def run(%{"id" => id, "input" => input} = kase, opts \\ []) do
    system = (opts[:brief] || Manager.brief()) <> @landing
    {:ok, calls} = Agent.start_link(fn -> [] end)
    {:ok, left} = Agent.start_link(fn -> recorded(kase) end)
    scratch = Path.join(System.tmp_dir!(), "manager-eval-#{System.unique_integer([:positive])}")
    File.mkdir_p!(scratch)

    result =
      Alloy.run(input,
        messages: Enum.flat_map(kase["prefix"] || [], &messages/1),
        provider:
          {AlloyClaudeCode,
           %{
             model: opts[:model] || @model,
             workdir: scratch,
             env: [{"DISABLE_AUTO_COMPACT", "1"}]
           }},
        tools: Enum.map(Manager.own_tools(%{"repo" => scratch}), &stub(&1, calls, left, kase)),
        working_directory: scratch,
        system_prompt: system,
        max_retries: 0,
        max_turns: 6
      )

    made = calls |> Agent.get(& &1) |> Enum.reverse()
    Enum.each([calls, left], &Agent.stop/1)
    File.rm_rf(scratch)

    {ended, text} =
      case result do
        {:ok, ran} -> {"ok", ran.text || ""}
        {:error, ran} -> {"errored: #{inspect(ran[:error] || ran, limit: 20)}", ""}
      end

    %{
      "id" => id,
      "ended" => ended,
      "calls" => made,
      "reply" => text,
      "looked" => Enum.any?(made, &(&1["name"] == "look")),
      "diverged" => Enum.any?(made, & &1["canned"]),
      "recorded" => %{
        "calls" => for(%{"call" => name} <- get_in(kase, ["recorded", "steps"]) || [], do: name),
        "reply" => get_in(kase, ["recorded", "reply"])
      }
    }
  end

  # One earlier turn as the provider's messages: what was said, each call with
  # its result, and the reply.
  defp messages(%{"in" => said} = turn) do
    steps = turn["steps"] || []
    results = for %{"result" => text, "id" => id} <- steps, into: %{}, do: {id, text}

    uses =
      for %{"call" => name, "id" => id} = call <- steps, is_map_key(results, id) do
        %{type: "tool_use", id: plain(id), name: name, input: call["args"] || %{}}
      end

    called =
      if uses == [],
        do: [],
        else: [
          Message.assistant_blocks(uses),
          Message.tool_results(
            Enum.map(uses, fn use ->
              id = Enum.find(Map.keys(results), &(plain(&1) == use.id))
              Message.tool_result_block(use.id, to_string(results[id]), false)
            end)
          )
        ]

    reply = if turn["out"] in [nil, ""], do: "(no reply)", else: turn["out"]
    [Message.user(said)] ++ called ++ [Message.assistant(reply)]
  end

  defp plain(id), do: String.replace(to_string(id), ~r/[^a-zA-Z0-9_-]/, "_")

  # What the record answered each tool in this turn, in order, and the last
  # thing a look said before it: a look the record never made is answered that.
  defp recorded(kase) do
    steps = get_in(kase, ["recorded", "steps"]) || []
    results = for %{"result" => text, "id" => id} <- steps, into: %{}, do: {id, text}

    by_tool =
      steps
      |> Enum.filter(&(is_map_key(&1, "call") and is_map_key(results, &1["id"])))
      |> Enum.group_by(& &1["call"], &results[&1["id"]])

    earlier =
      for turn <- kase["prefix"] || [],
          %{"call" => "look", "id" => id} <- turn["steps"] || [],
          %{"result" => text, "id" => ^id} <- turn["steps"] || [],
          do: text

    %{by_tool: by_tool, look: List.last(earlier)}
  end

  defp stub(tool, calls, left, _kase) do
    %{
      tool
      | execute: fn input, _context ->
          {text, canned} =
            Agent.get_and_update(left, fn state ->
              case state.by_tool[tool.name] do
                [text | rest] ->
                  {{to_string(text), false}, put_in(state.by_tool[tool.name], rest)}

                _none when tool.name == "look" and is_binary(state.look) ->
                  {{state.look, true}, state}

                _none when tool.name == "look" ->
                  {{"[]", true}, state}

                _none ->
                  {{"Not run: this is a replay, and the record has no answer for this call.",
                    true}, state}
              end
            end)

          call = %{"name" => tool.name, "input" => input, "canned" => canned}
          Agent.update(calls, &[call | &1])
          {:ok, text}
        end
    }
  end
end
