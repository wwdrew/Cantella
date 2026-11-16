defmodule SongOrbit.AcoustID.Fpcalc do
  @moduledoc """
  Makes a Chromaprint fingerprint with `fpcalc`, on this machine. Only
  reads the file.
  """

  @doc "`{:ok, %{duration: seconds, fingerprint: text}}`, or why not."
  def fingerprint(path) do
    case System.find_executable("fpcalc") do
      nil ->
        {:error, "fpcalc isn't installed"}

      fpcalc ->
        case System.cmd(fpcalc, ["-json", path], stderr_to_stdout: true) do
          {out, 0} ->
            case Jason.decode(out) do
              {:ok, %{"duration" => duration, "fingerprint" => fingerprint}} ->
                {:ok, %{duration: round(duration), fingerprint: fingerprint}}

              _ ->
                {:error, "fpcalc gave no fingerprint"}
            end

          {out, _status} ->
            {:error, out |> String.trim() |> String.slice(0, 200)}
        end
    end
  end
end
