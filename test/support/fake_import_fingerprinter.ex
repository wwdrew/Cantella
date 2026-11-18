defmodule Cantella.FakeImportFingerprinter do
  @moduledoc """
  Stands in for fpcalc when importing in tests, where downloaded files
  aren't Audio Files yet: a file's fingerprint is the first word of its
  name, so "01 Fisheye.flac" sounds like "01".
  """

  def fingerprint(path) do
    [word | _] = path |> Path.basename() |> String.split([" ", "."])
    {:ok, %{duration: 1, fingerprint: word}}
  end
end
