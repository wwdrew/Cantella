defmodule SongOrbit.FakeFingerprinter do
  @moduledoc """
  Stands in for fpcalc in tests: a file's fingerprint is its audio hash,
  so copies of the same audio share one. Tells the test process which
  files it read.
  """

  import Ecto.Query

  alias SongOrbit.Library.{AudioFile, StorageRoot}
  alias SongOrbit.Repo

  def fingerprint(path) do
    hash =
      Repo.one(
        from f in AudioFile,
          join: r in StorageRoot,
          on: r.id == f.storage_root_id,
          where: fragment("? || '/' || ?", r.path, f.relative_path) == ^path,
          select: f.audio_hash
      )

    for pid <- [self() | Process.get(:"$callers", [])], do: send(pid, {:fingerprinted, path})
    {:ok, %{duration: 1, fingerprint: Base.encode16(hash)}}
  end
end
