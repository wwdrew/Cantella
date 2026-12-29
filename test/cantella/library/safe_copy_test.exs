defmodule Cantella.Library.SafeCopyTest do
  @moduledoc """
  A file from a download or an upload is put into a Storage Root without
  following a link or overwriting anything (#202).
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

  test "paths that climb, or aren't relative, are refused", ctx do
    File.write!(ctx.source, "audio")

    for dest <- ["../escape.flac", "a/../../escape.flac", "/abs.flac", ""] do
      assert {:error, why} = place(ctx, nil, dest)
      assert is_binary(why), "#{inspect(dest)} went through"
    end

    assert {:error, _} = place(ctx, Path.join(ctx.outside, "secret"))
    assert files(ctx.root) == []
    refute File.exists?(Path.join(Path.dirname(ctx.root), "escape.flac"))
  end

  test "a messy but harmless path is tidied and stays inside the root", ctx do
    File.write!(ctx.source, "audio")

    assert :ok = place(ctx, nil, "a//b/./c.flac")
    assert files(ctx.root) == [Path.join(ctx.root, "a/b/c.flac")]
  end

  describe "rename/2 (#252)" do
    test "moves a file to a free name", ctx do
      File.write!(ctx.source, "AUDIO")
      to = Path.join(ctx.root, "new.flac")

      assert :ok = SafeCopy.rename(ctx.source, to)
      assert File.read!(to) == "AUDIO"
      refute File.exists?(ctx.source)
    end

    test "never replaces a file at the new name, and leaves the source alone", ctx do
      File.write!(ctx.source, "AUDIO")
      to = Path.join(ctx.root, "new.flac")
      File.write!(to, "ALREADY HERE")

      assert {:error, :taken} = SafeCopy.rename(ctx.source, to)
      assert File.read!(to) == "ALREADY HERE"
      assert File.read!(ctx.source) == "AUDIO"
    end

    test "a link at the new name counts as taken", ctx do
      File.write!(ctx.source, "AUDIO")
      to = Path.join(ctx.root, "new.flac")
      File.ln_s!(Path.join(ctx.outside, "secret"), to)

      assert {:error, :taken} = SafeCopy.rename(ctx.source, to)
      assert File.read!(Path.join(ctx.outside, "secret")) == "SECRET"
    end
  end

  describe "move_across/2 (#252)" do
    test "copies, then removes the source", ctx do
      File.write!(ctx.source, "AUDIO")
      to = Path.join(ctx.root, "new.flac")

      assert :ok = SafeCopy.move_across(ctx.source, to)
      assert File.read!(to) == "AUDIO"
      refute File.exists?(ctx.source)
      assert files(ctx.root) == [to]
    end

    test "never replaces a file at the new name, and leaves no hidden copy", ctx do
      File.write!(ctx.source, "AUDIO")
      to = Path.join(ctx.root, "new.flac")
      File.write!(to, "ALREADY HERE")

      assert {:error, :taken} = SafeCopy.move_across(ctx.source, to)
      assert File.read!(to) == "ALREADY HERE"
      assert File.read!(ctx.source) == "AUDIO"
      assert files(ctx.root) == [to]
    end
  end
end
