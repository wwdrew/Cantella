defmodule Cantella.Library.SafeCopy do
  @moduledoc """
  Puts a file from somewhere untrusted (a download, an upload) into a Storage
  Root without following a symbolic link or overwriting anything (#202).

  Elixir can't open a file "without following links", so this runs
  `priv/python/cantella_place.py`, which can. See that script for how.
  """

  @doc """
  Copies (or, with `move: true`, moves) `source`, a file under the folder
  `base`, to `dest`, a path relative to the Storage Root folder `root`.
  `tmp` is a hidden name for it while it is written.
  """
  @spec place(Path.t(), Path.t(), Path.t(), Path.t(), String.t(), keyword()) ::
          :ok | {:error, :not_plain | :taken | :linked_folder | String.t()}
  def place(base, source, root, dest, tmp, opts \\ []) do
    mode = if opts[:move], do: "move", else: "copy"
    script = Application.app_dir(:cantella, "priv/python/cantella_place.py")
    python = Cantella.Config.python()

    case System.cmd(python, ["-I", script, mode, base, source, root, dest, tmp],
           stderr_to_stdout: true
         ) do
      {_, 0} -> :ok
      {_, 2} -> {:error, :not_plain}
      {_, 3} -> {:error, :taken}
      {_, 4} -> {:error, :linked_folder}
      {output, _} -> {:error, String.trim(output)}
    end
  end
end
