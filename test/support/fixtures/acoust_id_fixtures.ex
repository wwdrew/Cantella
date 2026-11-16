defmodule SongOrbit.AcoustIDFixtures do
  @moduledoc """
  AcoustID answers shaped like the real lookup's (`meta=recordings
  releases tracks`), keyed by the fingerprint `SongOrbit.FakeFingerprinter`
  gives: the audio's hash.
  """

  import ExUnit.Callbacks, only: [on_exit: 1]

  @doc "Sets an AcoustID key for the test."
  def connect_acoustid do
    Application.put_env(:song_orbit, :acoustid_key, "test-key")
    on_exit(fn -> Application.delete_env(:song_orbit, :acoustid_key) end)
  end

  @doc """
  Answers lookups from `answers`: fingerprint (an audio hash) => `{score,
  [recording ids]}`, or a whole `results` list. Fingerprints not listed
  have no results.
  """
  def stub_acoustid(answers) do
    Req.Test.stub(SongOrbit.AcoustID.Client, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      params = URI.decode_query(body)

      if params["client"] != "test-key" do
        conn
        |> Plug.Conn.put_status(400)
        |> Req.Test.json(%{
          "status" => "error",
          "error" => %{"code" => 4, "message" => "invalid API key"}
        })
      else
        Req.Test.json(conn, %{
          "status" => "ok",
          "results" => results(answers[params["fingerprint"]])
        })
      end
    end)
  end

  defp results(nil), do: []
  defp results(results) when is_list(results), do: results

  defp results({score, recordings}) do
    [
      %{
        "id" => "acoustid-#{hd(recordings)}" |> uuid(),
        "score" => score,
        "recordings" =>
          Enum.map(recordings, fn id ->
            %{
              "id" => id,
              "title" => "A recording",
              "releases" => [
                %{
                  "id" => "09607242-9d17-3800-99f9-dd1933b49121",
                  "title" => "Blackjazz",
                  "country" => "NO",
                  "track_count" => 9,
                  "mediums" => [%{"position" => 1, "tracks" => [%{"position" => 1}]}]
                }
              ]
            }
          end)
      }
    ]
  end

  # A stable UUID for a name.
  def uuid(name) do
    <<a::32, b::16, c::16, d::16, e::48, _::binary>> = :crypto.hash(:sha, name)

    :io_lib.format("~8.16.0b-~4.16.0b-~4.16.0b-~4.16.0b-~12.16.0b", [a, b, c, d, e])
    |> to_string()
  end
end
