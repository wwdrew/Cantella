# PROTOTYPE — throwaway. Read-only pass over a music folder:
#   elixir prototypes/tag_io_spike/survey.exs examples
# For every file: split into skeleton + audio, reassemble, check byte equality,
# and report what container features turned up.

Code.require_file("split.ex", __DIR__)
Code.require_file("inventory.ex", __DIR__)
alias Spike.{Split, Inventory}

[root] = System.argv()

files =
  Path.wildcard(Path.join(root, "**/*.{flac,mp3,m4a}"))
  |> Enum.sort()

results =
  for path <- files do
    bin = File.read!(path)

    try do
      {:ok, split} = Split.split(bin)
      skel = Split.skeleton(bin, split)
      rebuilt = Split.restore(skel, Split.audio(bin, split))
      meta_bytes = skel |> Enum.filter(&match?({:meta, _}, &1)) |> Enum.map(&byte_size(elem(&1, 1))) |> Enum.sum()

      %{
        path: Path.relative_to(path, root),
        format: split.format,
        ok: rebuilt == bin,
        meta_kb: div(meta_bytes, 1024),
        size_kb: div(byte_size(bin), 1024),
        notes: split.notes,
        keys: Inventory.keys(bin, split)
      }
    rescue
      e -> %{path: Path.relative_to(path, root), format: :error, ok: false, error: Exception.message(e)}
    end
  end

IO.puts("\n== per-format")

for {fmt, rs} <- Enum.group_by(results, & &1.format) do
  ok = Enum.count(rs, & &1.ok)
  meta = rs |> Enum.map(&Map.get(&1, :meta_kb, 0))
  IO.puts("#{fmt}: #{ok}/#{length(rs)} byte-exact; skeleton KB min/median/max = #{Enum.min(meta)}/#{Enum.at(Enum.sort(meta), div(length(meta), 2))}/#{Enum.max(meta)}")
end

IO.puts("\n== container notes (count)")
results |> Enum.flat_map(&Map.get(&1, :notes, [])) |> Enum.frequencies() |> Enum.sort_by(&(-elem(&1, 1))) |> Enum.each(fn {n, c} -> IO.puts("  #{c}× #{inspect(n)}") end)

IO.puts("\n== tag keys seen (count of files)")

results
|> Enum.flat_map(&Enum.uniq(Map.get(&1, :keys, [])))
|> Enum.frequencies()
|> Enum.sort_by(&(-elem(&1, 1)))
|> Enum.map(fn {k, c} -> "#{k}(#{c})" end)
|> Enum.join("  ")
|> IO.puts()

IO.puts("\n== failures")
for r <- results, not r.ok, do: IO.puts("  #{r.path}: #{Map.get(r, :error, "rebuilt != original")}")
