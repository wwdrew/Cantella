# PROTOTYPE — throwaway. Edits COPIES of sample files with each candidate tool,
# then checks: audio bytes untouched? tags lost? does skeleton-restore give
# back the original byte-for-byte?
#
#   elixir edit_test.exs <examples dir> <scratch dir>
#
# Needs: taglib_edit binary and a python with mutagen in <scratch dir>.

Code.require_file("split.ex", __DIR__)
Code.require_file("inventory.ex", __DIR__)
alias Spike.{Split, Inventory}

[root, scratch] = System.argv()
work = Path.join(scratch, "work")
File.mkdir_p!(work)

# ID3v2.2 three-letter frames and v2.3-only frames, mapped to their v2.4 names.
id3_names = %{"TT1" => "TIT1", "TT2" => "TIT2", "TT3" => "TIT3", "TP1" => "TPE1", "TP2" => "TPE2", "TP3" => "TPE3",
  "TP4" => "TPE4", "TCM" => "TCOM", "TAL" => "TALB", "TRK" => "TRCK", "TPA" => "TPOS", "TYE" => "TDRC", "TYER" => "TDRC",
  "TCO" => "TCON", "TCP" => "TCMP", "TEN" => "TENC", "COM" => "COMM", "PIC" => "APIC", "ULT" => "USLT", "TBP" => "TBPM"}

normalise = fn keys ->
  keys
  |> Enum.reject(&String.starts_with?(&1, "<id3v2"))
  |> Enum.map(fn k ->
    case String.split(k, ":", parts: 2) do
      ["TXX", d] -> "TXXX:" <> d
      [id] -> Map.get(id3_names, id, id)
      _ -> k
    end
  end)
end

tag_values = fn path ->
  {out, 0} = System.cmd("ffprobe", ["-v", "error", "-show_entries", "format_tags", "-of", "json", path])
  (JSON.decode!(out)["format"]["tags"] || %{})
  |> Map.new(fn {k, v} -> {String.downcase(k), v} end)
  |> Map.drop(["title", "spike_custom"])
end

info = fn path ->
  bin = File.read!(path)
  {:ok, split} = Split.split(bin)
  %{bin: bin, split: split, keys: Inventory.keys(bin, split), hash: Split.audio_hash(bin, split)}
end

decoded_md5 = fn path ->
  {out, 0} = System.cmd("ffmpeg", ["-v", "error", "-i", path, "-map", "0:a:0", "-f", "md5", "-"])
  String.trim(out)
end

# Pick a varied sample rather than everything: per format, files with distinct container features.
all = Path.wildcard(Path.join(root, "**/*.{flac,mp3,m4a}")) |> Enum.sort()

samples =
  all
  |> Enum.map(fn p -> {p, info.(p)} end)
  |> Enum.uniq_by(fn {_, i} ->
    {i.split.format, Enum.sort(Enum.uniq(Enum.filter(i.keys, &String.starts_with?(&1, "<")))), length(i.keys) > 40,
     Enum.reject(i.split.notes, &match?({:top_level, _}, &1))}
  end)
  |> Enum.map(&elem(&1, 0))

tools = %{
  "taglib" => fn p -> System.cmd(Path.join(scratch, "taglib_edit"), [p], stderr_to_stdout: true) end,
  "mutagen" => fn p -> System.cmd(Path.join(scratch, "venv/bin/python"), [Path.join(__DIR__, "mutagen_edit.py"), p], stderr_to_stdout: true) end,
  "ffmpeg" => fn p ->
    tmp = p <> ".tmp" <> Path.extname(p)

    {o, c} =
      System.cmd("ffmpeg", ["-v", "error", "-y", "-i", p, "-map", "0", "-c", "copy", "-movflags", "use_metadata_tags",
                            "-metadata", "title=SPIKE TITLE", "-metadata", "SPIKE_CUSTOM=x", tmp],
        stderr_to_stdout: true
      )

    if c == 0, do: File.rename!(tmp, p)
    {o, c}
  end
}

IO.puts("samples:")
for s <- samples, do: IO.puts("  " <> Path.relative_to(s, root))

rows =
  for path <- samples, {tool, edit} <- Enum.sort(tools) do
    orig = info.(path)
    copy = Path.join(work, "#{tool}-#{Path.basename(path)}")
    File.cp!(path, copy)
    {out, code} = edit.(copy)

    if code != 0 do
      %{file: Path.basename(path), tool: tool, error: String.trim(out)}
    else
      edited = info.(copy)
      audio_same = edited.hash == orig.hash

      restored =
        if audio_same,
          do: Split.restore(Split.skeleton(orig.bin, orig.split), Split.audio(edited.bin, edited.split)) == orig.bin,
          else: :n_a

      %{
        file: Path.basename(path),
        fmt: orig.split.format,
        tool: tool,
        audio_same: audio_same,
        decoded_same: if(audio_same, do: true, else: decoded_md5.(copy) == decoded_md5.(path)),
        lost: (normalise.(orig.keys) -- normalise.(edited.keys)) |> Enum.uniq(),
        changed:
          (fn a, b -> for {k, v} <- a, b[k] != v, do: "#{k}: #{inspect(v)} -> #{inspect(b[k])}" end).(tag_values.(path), tag_values.(copy)),
        notes: {Enum.reject(orig.split.notes, &match?({:top_level, _}, &1)), Enum.reject(edited.split.notes, &match?({:top_level, _}, &1))},
        restored: restored
      }
    end
  end

IO.puts("")

for r <- rows do
  if r[:error] do
    IO.puts("#{r.tool} | #{r.file} | TOOL FAILED: #{r.error}")
  else
    {n0, n1} = r.notes
    notes = if n0 == n1, do: "", else: " | container #{inspect(n0)} -> #{inspect(n1)}"

    IO.puts(
      "#{r.tool} | #{r.fmt} | #{r.file} | audio bytes same: #{r.audio_same} | decoded same: #{r.decoded_same} | restore exact: #{r.restored} | lost: #{inspect(r.lost)} | changed: #{inspect(r.changed)}#{notes}"
    )
  end
end
