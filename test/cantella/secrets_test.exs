defmodule Cantella.SecretsTest do
  use Cantella.DataCase, async: true

  import Cantella.AccountsFixtures

  alias Cantella.{Accounts, Repo, Secrets}
  alias Cantella.Accounts.UserToken
  alias Cantella.Acquisition.{DownloadClient, Indexer}

  defp stored(table, column) do
    %{rows: [[value]]} = Repo.query!("SELECT #{column} FROM #{table}")
    value
  end

  test "passwords and keys are unreadable in the database, and whole in the app" do
    Repo.insert!(%DownloadClient{
      kind: "qbittorrent",
      name: "Q",
      url: "http://q",
      password: "hunter2",
      api_key: "abc123"
    })

    Repo.insert!(%Indexer{
      kind: "torznab",
      protocol: "torrent",
      seen_at: DateTime.utc_now(),
      name: "I",
      url: "http://i",
      api_key: "def456"
    })

    for {table, column, plain} <- [
          {"download_clients", "password", "hunter2"},
          {"download_clients", "api_key", "abc123"},
          {"acquisition_indexers", "api_key", "def456"}
        ] do
      value = stored(table, column)
      assert Secrets.encrypted?(value)
      refute value =~ plain
      assert Secrets.decrypt(value) == plain
    end

    assert Repo.one!(DownloadClient).password == "hunter2"
  end

  test "the same secret never reads the same twice, and a changed one isn't believed" do
    a = Secrets.encrypt("same")
    refute a == Secrets.encrypt("same")

    "enc1:" <> encoded = a
    <<head::binary-28, byte, rest::binary>> = Base.decode64!(encoded)
    tampered = "enc1:" <> Base.encode64(head <> <<Bitwise.bxor(byte, 1)>> <> rest)

    assert ExUnit.CaptureLog.capture_log(fn -> assert Secrets.decrypt(tampered) == nil end) =~
             "enter it again"
  end

  test "a secret saved before encryption still reads" do
    assert Secrets.decrypt("plain-old-key") == "plain-old-key"
    assert Secrets.decrypt(nil) == nil
    assert Secrets.encrypt(nil) == nil
  end

  test "the database holds nothing that logs in" do
    token = Accounts.generate_user_session_token(user_fixture())
    stored = Repo.one!(UserToken).token

    refute stored == token
    assert Accounts.get_user_by_session_token(token)
    refute Accounts.get_user_by_session_token(stored)
  end
end
