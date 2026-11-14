defmodule SongOrbitWeb.FormatTest do
  use ExUnit.Case, async: true

  alias SongOrbitWeb.Format

  test "file type badge labels show resolution only when it isn't CD quality" do
    assert Format.file_type(%{format: :flac, resolution: nil}) == "FLAC"
    assert Format.file_type(%{format: :flac, resolution: {24, 96_000}}) == "FLAC 24/96"
    assert Format.file_type(%{format: :flac, resolution: {24, 44_100}}) == "FLAC 24/44.1"
    assert Format.file_type(%{format: :flac, resolution: {16, 48_000}}) == "FLAC 16/48"
    assert Format.file_type(%{format: :opus, resolution: nil}) == "OPUS"
  end
end
