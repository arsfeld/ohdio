defmodule Ohdio.FakeTools do
  @moduledoc """
  Puts fake `python3` (for `priv/spotify.py`) and `ffmpeg` executables first on the PATH and points downloads at a
  temporary directory. Only for tests that are not async: the PATH is global.
  """

  import ExUnit.Callbacks

  def install(python_script) do
    dir = Path.join(System.tmp_dir!(), "ohdio_fake_#{System.unique_integer([:positive])}")
    bin = Path.join(dir, "bin")
    downloads = Path.join(dir, "downloads")
    File.mkdir_p!(bin)

    write_script(bin, "python3", python_script)
    # ffmpeg -hide_banner -nostats -y -i INPUT ... OUTPUT
    write_script(bin, "ffmpeg", ~S(for last; do :; done; cp "$5" "$last"))

    path = System.get_env("PATH")
    config = Application.get_env(:ohdio, :downloads)
    System.put_env("PATH", bin <> ":" <> path)
    Application.put_env(:ohdio, :downloads, Keyword.put(config, :output_dir, downloads))

    on_exit(fn ->
      System.put_env("PATH", path)
      Application.put_env(:ohdio, :downloads, config)
      File.rm_rf!(dir)
    end)

    downloads
  end

  defp write_script(bin, name, body) do
    file = Path.join(bin, name)
    File.write!(file, "#!/bin/sh\n" <> body <> "\n")
    File.chmod!(file, 0o755)
  end
end
