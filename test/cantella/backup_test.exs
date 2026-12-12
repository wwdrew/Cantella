defmodule Cantella.BackupTest do
  # Settings and the pg_dump program are app-wide.
  use Cantella.DataCase, async: false

  import Cantella.AccountsFixtures

  alias Cantella.Backup

  @moduletag :tmp_dir

  setup %{tmp_dir: dir} do
    admin = scope_fixture(:admin)
    on_exit(fn -> Application.delete_env(:cantella, :pg_dump) end)
    %{admin: admin, folder: Path.join(dir, "backups")}
  end

  # A stand-in for pg_dump that writes what it was asked for.
  defp pg_dump!(dir, body) do
    path = Path.join(dir, "pg_dump")
    File.write!(path, "#!/bin/sh\n" <> body)
    File.chmod!(path, 0o755)
    Application.put_env(:cantella, :pg_dump, path)
  end

  @ok ~S|for a in "$@"; do case "$a" in --file=*) printf dumped > "${a#--file=}";; esac; done|

  test "writes a private dump and keeps the newest few", %{
    admin: admin,
    folder: folder,
    tmp_dir: dir
  } do
    pg_dump!(dir, @ok)
    assert :ok = Backup.configure(admin, folder, 2)

    File.mkdir_p!(folder)

    for name <- ~w(cantella-2020-01-01-000000.dump cantella-2020-01-02-000000.dump mine.dump) do
      File.write!(Path.join(folder, name), "old")
    end

    assert {:ok, path} = Backup.run()
    assert File.read!(path) == "dumped"
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600

    assert Enum.sort(File.ls!(folder)) ==
             Enum.sort(["cantella-2020-01-02-000000.dump", "mine.dump", Path.basename(path)])

    assert Backup.status().last_success
    refute Backup.attention()
  end

  test "a failure leaves nothing half-written and needs attention", %{
    admin: admin,
    folder: folder,
    tmp_dir: dir
  } do
    pg_dump!(dir, "echo connection refused >&2; exit 1")
    assert :ok = Backup.configure(admin, folder, 2)

    assert {:error, why} = Backup.run()
    assert why =~ "connection refused"
    assert File.ls!(folder) == []
    assert Backup.attention() =~ "failed"
  end

  test "only an Admin chooses the folder, which must be writable", %{admin: admin} do
    assert {:error, :unauthorized} = Backup.configure(scope_fixture(:editor), "", 7)
    assert {:error, _} = Backup.configure(admin, "relative/path", 7)
    assert {:error, :keep} = Backup.configure(admin, "", 0)
  end
end
