defmodule Ohdio.CommandTest do
  # Not async: capture_log/1 reads the global logger and the level is changed.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Ohdio.Command

  setup do
    level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: level) end)
  end

  test "returns the output and exit code like System.cmd" do
    capture_log(fn ->
      assert {"one\ntwo\n", 3} =
               Command.run("sh", ["-c", "echo one; echo two >&2; exit 3"], label: "t")
    end)
  end

  test "logs start, every output line and the exit code with the label" do
    log =
      capture_log(fn ->
        Command.run("sh", ["-c", "echo one; printf two; exit 3"], label: "audiobook 7")
      end)

    assert log =~ "[audiobook 7] starting: sh -c"
    assert log =~ "[audiobook 7] sh: one"
    assert log =~ "[audiobook 7] sh: two"
    assert log =~ ~r/\[audiobook 7\] sh exited with 3 after \d+ms/
  end

  test "logs lines while the command is still running" do
    parent = self()
    release = Path.join(System.tmp_dir!(), "ohdio_cmd_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm(release) end)

    handler = :"cmd_test_#{System.unique_integer([:positive])}"
    :ok = :logger.add_handler(handler, __MODULE__.Forwarder, %{config: %{pid: parent}})
    on_exit(fn -> :logger.remove_handler(handler) end)

    script = "echo early; while [ ! -e #{release} ]; do sleep 0.05; done"

    capture_log(fn ->
      task = Task.async(fn -> Command.run("sh", ["-c", script], label: "live") end)
      assert_receive {:log, "[live] sh: early"}, 5_000
      assert Task.yield(task, 0) == nil
      File.write!(release, "")
      assert {"early\n", 0} = Task.await(task)
    end)
  end

  test "reports a silent command as still running" do
    log =
      capture_log(fn ->
        Command.run("sh", ["-c", "sleep 0.4"], label: "quiet", heartbeat: 100)
      end)

    assert log =~ ~r/\[quiet\] sh still running after \d+s/
  end

  test "keeps the output out of the log when log_output is false" do
    log =
      capture_log(fn ->
        assert {"huge json\n", 0} =
                 Command.run("sh", ["-c", "echo huge json #"], label: "t", log_output: false)
      end)

    refute log =~ "sh: huge json"
    assert log =~ "sh exited with 0"
  end

  test "survives output that is not valid UTF-8 and carriage returns" do
    log =
      capture_log(fn ->
        assert {<<"a", 0xC3, "b\rc\n">>, 0} =
                 Command.run("sh", ["-c", ~S(printf 'a\303b\rc\n')], label: "t")
      end)

    assert log =~ "sh: a\uFFFDb"
    assert log =~ "sh: c"
  end
end

defmodule Ohdio.CommandTest.Forwarder do
  def log(%{msg: {:string, msg}}, %{config: %{pid: pid}}),
    do: send(pid, {:log, IO.chardata_to_string(msg)})

  def log(_event, _config), do: :ok
end
