defmodule Cantella.Config do
  @moduledoc """
  The settings that come from the environment (`config/runtime.exs`), read
  in one place so every part of Cantella agrees on them. Switches an Admin
  can change live in the app's settings instead, never here.
  """

  @doc "The Python that runs the tag script (`CANTELLA_PYTHON`, else `python3`)."
  @spec python() :: String.t()
  def python, do: Application.get_env(:cantella, :python, "python3")
end
