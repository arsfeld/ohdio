defmodule Ohdio.Command.LineLogger do
  @moduledoc """
  A collectable for `System.cmd/3` that logs complete lines as they arrive and collects
  into the whole output as a binary.
  """

  defstruct [:prefix, log?: true, pending: "", output: []]

  defimpl Collectable do
    require Logger

    def into(logger), do: {logger, &collect/2}

    defp collect(state, {:cont, chunk}) do
      state = %{state | output: [state.output, chunk]}

      if state.log? do
        # Progress bars end their updates with \r instead of \n
        {lines, [pending]} =
          (state.pending <> chunk) |> :binary.split(["\n", "\r"], [:global]) |> Enum.split(-1)

        Enum.each(lines, &log_line(state.prefix, &1))
        %{state | pending: pending}
      else
        state
      end
    end

    defp collect(state, :done) do
      log_line(state.prefix, state.pending)
      IO.iodata_to_binary(state.output)
    end

    defp collect(_state, :halt), do: :ok

    defp log_line(prefix, line) do
      # The tools can emit bytes that are not UTF-8, which the logger cannot print
      line = line |> String.replace_invalid() |> String.trim_trailing()
      if line != "", do: Logger.info("#{prefix}: #{line}")
    end
  end
end
