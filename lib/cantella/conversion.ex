defmodule Cantella.Conversion do
  @moduledoc """
  Converting music to other formats as Copies (#37): the ffmpeg to use,
  what it can encode, and each target format's quality, all set by an
  Admin over the defaults below.

  AAC goes through the best encoder the ffmpeg has: Apple's AudioToolbox
  (true VBR), then Fraunhofer's libfdk_aac (VBR), then ffmpeg's own AAC
  (a fixed bitrate; its VBR is experimental). The stock Debian ffmpeg has
  only the last, so pointing Cantella at another ffmpeg build is a
  setting too.
  """

  alias Cantella.Conversion.{Config, Runs}

  defdelegate formats(), to: Config
  defdelegate tvbr_values(), to: Config
  defdelegate format_name(format), to: Config
  defdelegate encoder_name(encoder), to: Config

  defdelegate ffmpeg_path(), to: Config
  defdelegate set_ffmpeg_path(scope, path), to: Config
  defdelegate ffmpeg(), to: Config
  defdelegate aac_encoder(ffmpeg), to: Config
  defdelegate missing_formats(ffmpeg), to: Config

  defdelegate start(), to: Config
  defdelegate concurrency(), to: Config
  defdelegate set_concurrency(scope, n), to: Config
  defdelegate apply_concurrency(), to: Config

  defdelegate settings(), to: Config
  defdelegate defaults(), to: Config
  defdelegate set_quality(scope, format, params), to: Config
  defdelegate set_quality(scope, format, params, encoder), to: Config
  defdelegate reset_quality(scope), to: Config
  defdelegate encoder_args(format, settings, aac_encoder), to: Config
  defdelegate encoder_args(format, settings, aac_encoder, source), to: Config

  defdelegate plan(scope, release_id, root_id, format), to: Runs
  defdelegate plan_many(scope, release_ids, root_id, format), to: Runs
  defdelegate create(scope, release_id, plan), to: Runs
  defdelegate create_many(scope, plans), to: Runs
  defdelegate cancel(scope, batch_id), to: Runs
  defdelegate signature(file), to: Runs
  defdelegate perform_copy(id), to: Runs
  defdelegate scan_root(root_id), to: Runs
  defdelegate link_scanned(), to: Runs
  defdelegate get_run!(id), to: Runs
  defdelegate get_batch(id), to: Runs
  defdelegate runs_for_release(release_id), to: Runs
  defdelegate runs_for_release(release_id, limit), to: Runs
  defdelegate subscribe(batch_id), to: Runs
end
