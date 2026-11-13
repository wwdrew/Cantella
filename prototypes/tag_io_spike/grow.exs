# PROTOTYPE — throwaway. elixir grow.exs $SCRATCH <files...> (run from this folder)
# Force metadata growth beyond padding, then check audio identity + exact restore.
Code.require_file("split.ex", File.cwd!())
alias Spike.Split
[scratch | files] = System.argv()
big = String.duplicate("A", 200_000)
tools = [
  {"taglib", fn p -> System.cmd(Path.join(scratch, "taglib_edit"), [p, big]) end},
  {"mutagen", fn p -> System.cmd(Path.join(scratch, "venv/bin/python"), ["mutagen_edit.py", p, big]) end}
]
for f <- files, {name, edit} <- tools do
  orig = File.read!(f); {:ok, so} = Split.split(orig)
  copy = Path.join([scratch, "work", "grow-#{name}-#{Path.basename(f)}"]); File.cp!(f, copy)
  {_, 0} = edit.(copy)
  ed = File.read!(copy); {:ok, se} = Split.split(ed)
  [{:audio, a0, _}] = for {:audio, _, _} = s <- so.segments, do: s
  [{:audio, a1, _}] = for {:audio, _, _} = s <- se.segments, do: s
  same = Split.audio_hash(orig, so) == Split.audio_hash(ed, se)
  exact = same and Split.restore(Split.skeleton(orig, so), Split.audio(ed, se)) == orig
  {_, play} = System.cmd("ffmpeg", ["-v", "error", "-i", copy, "-f", "null", "-"], stderr_to_stdout: true)
  IO.puts("#{name} #{so.format}: audio moved #{a0} -> #{a1} | audio bytes same: #{same} | restore exact: #{exact} | edited file decodes: #{play == 0}")
end
