defmodule SongOrbitWeb.Format do
  @moduledoc "Human-readable sizes, durations and times for templates."

  @kb 1024
  @mb 1024 * 1024
  @gb 1024 * 1024 * 1024

  def size(nil), do: nil
  def size(bytes) when bytes < @kb, do: "#{bytes} B"
  def size(bytes) when bytes < @mb, do: "#{Float.round(bytes / @kb, 1)} KB"
  def size(bytes) when bytes < @gb, do: "#{Float.round(bytes / @mb, 1)} MB"
  def size(bytes), do: "#{Float.round(bytes / @gb, 2)} GB"

  def duration(nil), do: nil

  def duration(ms) do
    total = div(ms + 500, 1000)
    {h, m, s} = {div(total, 3600), div(rem(total, 3600), 60), rem(total, 60)}
    pad = &String.pad_leading(Integer.to_string(&1), 2, "0")
    if h > 0, do: "#{h}:#{pad.(m)}:#{pad.(s)}", else: "#{m}:#{pad.(s)}"
  end

  def datetime(nil), do: nil
  def datetime(%DateTime{} = dt), do: Calendar.strftime(dt, "%-d %b %Y, %H:%M UTC")
end
