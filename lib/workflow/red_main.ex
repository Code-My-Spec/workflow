defmodule Workflow.RedMain do
  @moduledoc """
  Who fixes a red main. Seen live: two works landed onto a red main, each was
  told its ci red for the same failing tests, and each burned turns fixing it.
  The first work told red owns fixing it and is sent back as ever; one told red
  for failing tests all among the owner's waits, parked at ci, holding no slot
  and running no turn, until the owner's ci goes green (it is then done: main is
  green at a commit holding its own) or the owner ends without (the first waiting
  takes over). Kept in the project's works directory, as works in flight are.
  """

  defp path, do: Path.join([Workflow.Run.works_dir(), "main", "red.json"])

  @doc """
  Told a red ci for `id`: `{:waits, owner}` where another work owns this same red,
  `id` kept among those waiting with `payload`; else `:back`, sent back as ever,
  owning it where nobody did.
  """
  @spec red(String.t(), map()) :: :back | {:waits, String.t()}
  def red(id, payload) do
    failing = List.wrap(payload["failing"])

    change(fn
      %{"owner" => owner} = red when owner != id ->
        if failing != [] and failing -- List.wrap(red["failing"]) == [] do
          waiting = Enum.reject(red["waiting"] || [], &(&1["id"] == id))

          {{:waits, owner},
           Map.put(red, "waiting", waiting ++ [%{"id" => id, "payload" => payload}])}
        else
          # Its own red, not main's: its to fix.
          {:back, red}
        end

      red ->
        {:back, Map.merge(red || %{"waiting" => []}, %{"owner" => id, "failing" => failing})}
    end)
  end

  @doc "A ci not red for `id`: where it owned the red main, the works waiting on it, and none own it."
  @spec green(String.t()) :: [String.t()]
  def green(id) do
    change(fn
      %{"owner" => ^id} = red -> {Enum.map(red["waiting"] || [], & &1["id"]), nil}
      red -> {[], red}
    end)
  end

  @doc """
  `id` ended: where it owned the red main, the first waiting takes it over, and
  `{its id, its red ci}` is answered, to run it on from; else nil.
  """
  @spec ended(String.t()) :: {String.t(), map()} | nil
  def ended(id) do
    change(fn
      %{"owner" => ^id, "waiting" => [%{"id" => next, "payload" => payload} | rest]} = red ->
        failing = List.wrap(payload["failing"])

        {{next, payload},
         %{red | "owner" => next, "waiting" => rest} |> Map.put("failing", failing)}

      %{"owner" => ^id} ->
        {nil, nil}

      red ->
        {nil, red}
    end)
  end

  # One read, change and write at a time; a red main of nil is none.
  defp change(fun) do
    path = path()

    :global.trans({{__MODULE__, path}, self()}, fn ->
      found =
        with {:ok, json} <- File.read(path),
             {:ok, %{} = red} <- Jason.decode(json),
             do: red,
             else: (_none -> nil)

      {answer, kept} = fun.(found)

      cond do
        kept == found ->
          :ok

        is_nil(kept) ->
          File.rm(path)

        true ->
          File.mkdir_p!(Path.dirname(path))
          File.write!(path, Jason.encode!(kept))
      end

      answer
    end)
  end
end
