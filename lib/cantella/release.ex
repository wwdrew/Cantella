defmodule Cantella.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :cantella

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Checks that what the app reads from the image at run time is there:
  files shipped in `priv`, the external tools, and Python's mutagen. Prints
  one line each and halts non-zero if any is missing. Run against a built
  image: `bin/cantella eval Cantella.Release.check`.
  """
  def check do
    load_app()
    Application.ensure_all_started(:jason)

    python = Cantella.Config.python()

    checks = [
      {"EAC language tables", fn -> eac_tables() end},
      {"tag script", fn -> exists(Application.app_dir(@app, "priv/python/cantella_tags.py")) end},
      {"file placing script",
       fn -> exists(Application.app_dir(@app, "priv/python/cantella_place.py")) end},
      {"asset manifest",
       fn -> exists(Application.app_dir(@app, "priv/static/cache_manifest.json")) end},
      {"ffprobe", fn -> executable("ffprobe") end},
      {"python (#{python})", fn -> executable(python) end},
      {"mutagen", fn -> mutagen(python) end}
    ]

    failures =
      for {name, fun} <- checks, result = fun.(), result != :ok do
        IO.puts("FAIL  #{name}: #{elem(result, 1)}")
        name
      end

    for {name, _} <- checks, name not in failures, do: IO.puts("ok    #{name}")
    if failures != [], do: System.halt(1)
  end

  defp eac_tables do
    with nil <- Cantella.RipLogs.EAC.language("Exact Audio Copy V1.6 from 23 October 2020"),
         text when is_binary(text) <- Cantella.RipLogs.EAC.translate("x", "de") do
      :ok
    else
      _ -> :ok
    end
  rescue
    error -> {:error, Exception.message(error)}
  end

  defp exists(path), do: if(File.exists?(path), do: :ok, else: {:error, "missing: #{path}"})

  defp executable(name),
    do: if(System.find_executable(name), do: :ok, else: {:error, "not on PATH"})

  defp mutagen(python) do
    case System.find_executable(python) do
      nil ->
        {:error, "no python"}

      path ->
        case System.cmd(path, ["-I", "-c", "import mutagen"], stderr_to_stdout: true) do
          {_, 0} -> :ok
          {out, _} -> {:error, String.trim(out)}
        end
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    # Many platforms require SSL when connecting to the database
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
