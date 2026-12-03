defmodule Workflow.StopWithInput do
  @moduledoc """
  Stops the loop when its standard input ends. Started when
  `WORKFLOW_STOP_WITH_INPUT` is set, which `cli\\service.ps1` does on Windows:
  the loop's input is then a pipe only that script holds, so the loop goes
  down with the scheduled task however the task ends.
  """
  use Task, restart: :temporary

  def start_link(_opts), do: Task.start_link(__MODULE__, :stop_when_input_ends, [])

  @doc "Reads `device` to its end, then calls `stop`."
  @spec stop_when_input_ends(IO.device(), (-> any())) :: any()
  def stop_when_input_ends(device \\ :stdio, stop \\ &stop/0) do
    case IO.read(device, :line) do
      "" <> _line -> stop_when_input_ends(device, stop)
      _eof_or_error -> stop.()
    end
  end

  # Stops in order; a stop that hangs is cut short.
  defp stop do
    System.stop()
    Process.sleep(15_000)
    System.halt(1)
  end
end
