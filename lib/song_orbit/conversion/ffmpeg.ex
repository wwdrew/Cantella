defmodule SongOrbit.Conversion.Ffmpeg do
  @moduledoc """
  What an ffmpeg is: its version and which of the encoders conversion
  uses it has. Asked once per path while the app runs, or again on
  request.
  """

  @wanted ~w(aac_at libfdk_aac aac libopus libmp3lame alac flac)

  @type t :: %{path: String.t(), version: String.t(), encoders: [String.t()]}

  @doc "Probes the ffmpeg at `path` (or named on the PATH), from the cache when it can."
  @spec probe(String.t()) :: {:ok, t} | {:error, :not_found | :not_ffmpeg}
  def probe(path) do
    key = {__MODULE__, path}

    case :persistent_term.get(key, nil) do
      nil ->
        result = probe!(path)
        if match?({:ok, _}, result), do: :persistent_term.put(key, result)
        result

      cached ->
        cached
    end
  end

  @doc "Forgets what was learnt of every ffmpeg, so the next probe asks again."
  def forget do
    for {{__MODULE__, _} = key, _} <- :persistent_term.get(), do: :persistent_term.erase(key)
    :ok
  end

  defp probe!(path) do
    with executable when is_binary(executable) <- executable(path),
         {version, 0} <- cmd(executable, ["-hide_banner", "-version"]),
         "ffmpeg version " <> _ = line <- version |> String.split("\n") |> hd(),
         {list, 0} <- cmd(executable, ["-hide_banner", "-encoders"]) do
      encoders =
        for line <- String.split(list, "\n"),
            [_, name] <- [Regex.run(~r/^\s*A[A-Z.]{5}\s+(\S+)/, line)],
            name in @wanted,
            do: name

      {:ok,
       %{
         path: executable,
         version:
           line |> String.replace_prefix("ffmpeg version ", "") |> String.split(" ") |> hd(),
         encoders: encoders
       }}
    else
      nil -> {:error, :not_found}
      _ -> {:error, :not_ffmpeg}
    end
  end

  defp executable(path) do
    if String.contains?(path, "/") do
      if File.regular?(path), do: path
    else
      System.find_executable(path)
    end
  end

  defp cmd(executable, args) do
    System.cmd(executable, args, stderr_to_stdout: true)
  rescue
    _ -> {"", 1}
  end
end
