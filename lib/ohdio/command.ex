defmodule Ohdio.Command do
  @moduledoc """
  Runs external tools (yt-dlp, spotdl, ffmpeg) and logs what they do as they do it.

  `System.cmd/3` alone returns output only once the command exits, so a playlist that takes
  many minutes is indistinguishable from a stuck one. This logs the start, each output line
  as it arrives, a "still running" line at intervals, and the exit code with the duration.
  """

  alias Ohdio.Command.LineLogger
  require Logger

  @heartbeat :timer.seconds(60)

  @doc """
  Runs `command` and returns `{output, exit_code}`, like `System.cmd/3`.

  ## Options

    * `:label` - identifies the work in every log line, e.g. `"audiobook 12"` (required)
    * `:log_output` - set to `false` when stdout is data, such as JSON. Only stdout is
      captured then; stderr goes to the application's own stderr. Defaults to `true`
    * `:heartbeat` - milliseconds between "still running" lines
  """
  def run(command, args, opts) do
    label = Keyword.fetch!(opts, :label)
    log_output? = Keyword.get(opts, :log_output, true)
    prefix = "[#{label}] #{command}"
    started = System.monotonic_time(:millisecond)

    Logger.info("[#{label}] starting: #{Enum.join([command | args], " ")}")

    {:ok, timer} =
      :timer.apply_interval(
        Keyword.get(opts, :heartbeat, @heartbeat),
        __MODULE__,
        :log_still_running,
        [prefix, started]
      )

    try do
      {collected, code} =
        System.cmd(command, args,
          # Python block-buffers a pipe, which would hold every line back until exit
          env: [{"PYTHONUNBUFFERED", "1"}],
          stderr_to_stdout: log_output?,
          into: %LineLogger{prefix: prefix, log?: log_output?}
        )

      level = if code == 0, do: :info, else: :error
      Logger.log(level, "#{prefix} exited with #{code} after #{elapsed(started)}ms")

      {collected, code}
    after
      :timer.cancel(timer)
    end
  end

  @doc false
  def log_still_running(prefix, started) do
    Logger.info("#{prefix} still running after #{div(elapsed(started), 1000)}s")
  end

  defp elapsed(started), do: System.monotonic_time(:millisecond) - started
end
