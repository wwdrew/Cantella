defmodule Cantella.Library.SafeCopyTest do
  @moduledoc """
  A file from a download or an upload is put into a Storage Root without
  following a link or overwriting anything (#202). The script opens every
  step with O_NOFOLLOW, so there is no window to win; these check each case.
  """
  use ExUnit.Case, async: true

  alias Cantella.Library.SafeCopy

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp} do
    paths = %{
      base: Path.join(tmp, "download"),
      root: Path.join(tmp, "library"),
      outside: Path.join(tmp, "outside")
    }

    Enum.each(Map.values(paths), &File.mkdir_p!/1)
    File.write!(Path.join(paths.outside, "secret"), "SECRET")
    Map.put(paths, :source, Path.join(paths.base, "01.flac"))
  end

  defp place(ctx, source \\ nil, dest \\ "Artist/Album/01.flac", opts \\ []),
    do: SafeCopy.place(ctx.base, source || ctx.source, ctx.root, dest, ".partial", opts)

  defp files(dir),
    do:
      dir |> Path.join("**/*") |> Path.wildcard(match_dot: true) |> Enum.filter(&File.regular?/1)

  test "copies a plain file, makes its folders, keeps its permissions, leaves the source", ctx do
    File.write!(ctx.source, "audio")
    File.chmod!(ctx.source, 0o600)

    assert :ok = place(ctx)

    dest = Path.join(ctx.root, "Artist/Album/01.flac")
    assert File.read!(dest) == "audio"
    assert {:ok, %File.Stat{mode: mode}} = File.stat(dest)
    assert Bitwise.band(mode, 0o777) == 0o600
    assert File.exists?(ctx.source)
    assert files(ctx.root) == [dest], "no hidden partial file is left behind"
  end

  test "a move takes the source away once the copy is in place", ctx do
    File.write!(ctx.source, "audio")

    assert :ok = place(ctx, nil, "01.flac", move: true)

    assert File.read!(Path.join(ctx.root, "01.flac")) == "audio"
    refute File.exists?(ctx.source)
  end

  test "a source that is a symlink is refused, and nothing is created", ctx do
    File.ln_s!(Path.join(ctx.outside, "secret"), ctx.source)

    assert {:error, :not_plain} = place(ctx)
    assert files(ctx.root) == []
    assert File.read!(Path.join(ctx.outside, "secret")) == "SECRET"
  end

  test "a source inside a folder that is a symlink is refused", ctx do
    File.ln_s!(ctx.outside, Path.join(ctx.base, "linked"))

    assert {:error, :not_plain} = place(ctx, Path.join(ctx.base, "linked/secret"))
    assert files(ctx.root) == []
  end

  test "a move never takes away a source it refused", ctx do
    File.ln_s!(Path.join(ctx.outside, "secret"), ctx.source)

    assert {:error, :not_plain} = place(ctx, nil, "01.flac", move: true)
    assert {:ok, %File.Stat{type: :symlink}} = File.lstat(ctx.source)
  end

  test "a destination folder that is a symlink is never written through", ctx do
    File.write!(ctx.source, "audio")
    File.ln_s!(ctx.outside, Path.join(ctx.root, "Artist"))

    assert {:error, :linked_folder} = place(ctx)
    assert files(ctx.outside) == [Path.join(ctx.outside, "secret")]
  end

  test "a destination that is a symlink is not written through, nor overwritten", ctx do
    File.write!(ctx.source, "audio")
    File.ln_s!(Path.join(ctx.outside, "secret"), Path.join(ctx.root, "01.flac"))

    assert {:error, :taken} = place(ctx, nil, "01.flac")
    assert File.read!(Path.join(ctx.outside, "secret")) == "SECRET"
  end

  test "a name that is taken is never overwritten", ctx do
    File.write!(ctx.source, "new")
    File.mkdir_p!(Path.join(ctx.root, "Artist/Album"))
    File.write!(Path.join(ctx.root, "Artist/Album/01.flac"), "old")

    assert {:error, :taken} = place(ctx)
    assert File.read!(Path.join(ctx.root, "Artist/Album/01.flac")) == "old"
    assert File.exists?(ctx.source), "and a move doesn't lose the source either"
    assert {:error, :taken} = place(ctx, nil, "Artist/Album/01.flac", move: true)
    assert File.exists?(ctx.source)
  end

  test "a leftover partial file from a cut-off import doesn't get in the way", ctx do
    File.write!(ctx.source, "audio")
    File.write!(Path.join(ctx.root, ".partial"), "half")

    assert :ok = place(ctx, nil, "01.flac")
    assert File.read!(Path.join(ctx.root, "01.flac")) == "audio"
    refute File.exists?(Path.join(ctx.root, ".partial"))
  end

  test "paths that climb, or aren't paths, are refused", ctx do
    File.write!(ctx.source, "audio")

    for dest <- [
          "../escape.flac",
          "a/../../escape.flac",
          "/abs.flac",
          "a//b.flac",
          "./x.flac",
          ""
        ] do
      assert {:error, why} = place(ctx, nil, dest)
      assert is_binary(why) or why in [:linked_folder, :not_plain, :taken], "#{dest} went through"
    end

    assert {:error, _} = place(ctx, Path.join(ctx.outside, "secret"))
    assert files(ctx.root) == []
    refute File.exists?(Path.join(Path.dirname(ctx.root), "escape.flac"))
  end

  test "it still works, and still never overwrites, where there are no hard links", ctx do
    File.write!(ctx.source, "audio")
    File.write!(Path.join(ctx.root, "taken.flac"), "old")
    script = Application.app_dir(:cantella, "priv/python/cantella_place.py")

    # The script, run with os.link failing the way a share without hard links does.
    run = fn dest ->
      code = """
      import errno, os, runpy, sys
      def no_link(*a, **k):
          raise OSError(errno.EPERM, "no hard links here")
      os.link = no_link
      sys.argv = [#{inspect(script)}, "copy", #{inspect(ctx.base)}, #{inspect(ctx.source)}, #{inspect(ctx.root)}, #{inspect(dest)}, ".partial"]
      runpy.run_path(#{inspect(script)}, run_name="__main__")
      """

      System.cmd(Cantella.Config.python(), ["-c", code], stderr_to_stdout: true)
    end

    assert {_, 0} = run.("fresh.flac")
    assert File.read!(Path.join(ctx.root, "fresh.flac")) == "audio"

    assert {_, 3} = run.("taken.flac")
    assert File.read!(Path.join(ctx.root, "taken.flac")) == "old"
    refute File.exists?(Path.join(ctx.root, ".partial"))
  end
end
