import functools
import json
import logging
import math
import os
import unicodedata
from collections.abc import Callable, Collection, Iterator
from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import fields, replace
from pathlib import Path
from typing import Any

from app.core.disk_full import DISK_FULL_CATEGORY, is_disk_full
from app.database.tracks import year_from_date
from app.models.edit_fields import EDIT_FIELD_SPECS, TAG_NUMBER_MAX, TAG_TEXT_MAX_CHARS
from app.models.track_meta_data import TrackMetaData
from app.services import audio_identity, kept_tags
from app.services.ffmpeg_runner import (
    CONTENT_FAILURES,
    NO_OPTIONS,
    NOT_FOUND,
    CaptureOverflow,
    CaptureTimeout,
    FfmpegError,
    ToolOptions,
    describe_tool_error,
    exit_category,
    run_capture,
    run_ffmpeg,
    scaled_timeout,
    thread_args,
)
from app.services.file_ops import COPY_BLOCK_BYTES, OpenedSource, left_its_path
from app.services.identity_reasons import CaptureFailed
from app.services.import_outcome import tell_operator
from app.services.media_input import ffmpeg_input_args

logger = logging.getLogger(__name__)

# stdout bounds for the probes: the metadata JSON can carry large tags; the
# bitrate and quick-check probes print a few bytes.
METADATA_PROBE_MAX_STDOUT_BYTES = 16 * 1024 * 1024
SHORT_PROBE_MAX_STDOUT_BYTES = 64 * 1024
# One embedded picture; more than this is not a cover.
COVER_ART_MAX_BYTES = 16 * 1024 * 1024
COVER_ART_MAX_PIXELS = 36_000_000

# The tags that may hold a total after the number.
_NUMBER_TAGS = frozenset(spec.file_tag for spec in EDIT_FIELD_SPECS if spec.value_type == "int")


class TagWriteError(Exception):
    """Raised when writing tags to a master file fails (ffmpeg non-zero exit,
    timeout, tags that could not be kept, or the re-probe verification did not
    confirm the change).
    ``category`` is the tool's own, when it was the tool that failed. ``is_final``:
    it comes from the file itself, so the same write fails every time."""

    def __init__(
        self, message: str, *, category: str | None = None, is_final: bool = False
    ) -> None:
        super().__init__(message)
        self.category = category
        self.is_final = is_final


class TagReadbackError(TagWriteError):
    """The tags were written, but the written copy could not be read back (the
    re-probe refused it or could not run). It says nothing about whether the tags are in it."""


def build_ffmpeg_tags(fields: dict) -> dict[str, str | None]:
    """Map DB columns to ffmpeg metadata keys for the columns present in
    ``fields``: a present ``None`` clears the tag, an absent column leaves the
    file's tag untouched (the caller decides which columns to give).
    ``year``/``date`` both target the file's ``date`` tag — an explicit
    ``date`` wins, else ``year``."""
    tags: dict[str, str | None] = {}
    for spec in EDIT_FIELD_SPECS:
        if spec.key not in fields or (spec.key == "year" and "date" in fields):
            continue
        value = fields[spec.key]
        tags[spec.file_tag] = None if value is None else str(value)
    return tags


def _are_in_reach(source: Path, dest: Path) -> bool:
    """Whether ``source`` can be read and a file can be made beside ``dest``."""
    try:
        with source.open("rb") as file:
            file.read(1)
    except OSError:
        return False
    return os.access(dest.parent, os.W_OK)


def is_wav(file_path: Path) -> bool:
    """WAV master tagging is out of scope (RIFF tag support is too
    lossy), so the orchestration degrades a ``db_and_master`` WAV edit to
    DB-only. Keyed off the extension — cheap and good enough for the gate."""
    return file_path.suffix.lower() == ".wav"


def _probe_for_write(path: Path, options: ToolOptions) -> dict | None:
    """ffprobe's answer under the options of a tag write. Raises ProbeUnavailable."""
    with tool_options(options), probe_unavailable_raises():
        return ffprobe_for_metadata(path, options.input_format)


def _with_total(number: str, in_file: object) -> str:
    """``number`` with the total that follows the number in the file's tag."""
    total = _parse_track_number(str(in_file).partition("/")[2])
    return f"{number}/{total}" if total else number


def _tags_to_write(
    source: Path, tags: dict[str, str | None], unedited: Collection[str], options: ToolOptions
) -> dict[str, str | None]:
    """``tags`` without the ``unedited`` ones ``source`` has already, the numbers with
    the totals it has. The file is read only when that can change something."""
    if not unedited and not any(tags.get(tag) for tag in _NUMBER_TAGS):
        return tags
    try:
        # A file ffprobe refuses has no tags to keep: ffmpeg refuses it with its own reason.
        probed = _probe_for_write(source, options) or {}
    except ProbeUnavailable as e:
        raise TagWriteError("the file's tags could not be read") from e
    metadata = build_track_metadata(probed)
    as_read = {} if metadata is None else build_ffmpeg_tags(metadata.model_dump())
    in_file = _format_tags(probed)
    return {
        tag: _with_total(value, in_file.get(tag)) if value and tag in _NUMBER_TAGS else value
        for tag, value in tags.items()
        if tag not in unedited or nfc_text(value) != nfc_text(as_read.get(tag))
    }


def nfc_text[T](value: T) -> T | str:
    """``value`` NFC-normalised when it is a string; anything else unchanged."""
    return unicodedata.normalize("NFC", value) if isinstance(value, str) else value


def _put_back_tags(source: Path, dest: Path, edited: Collection[str]) -> None:
    """``kept_tags.put_back_tags``; raises ``TagWriteError``, ``dest`` removed."""
    try:
        kept_tags.put_back_tags(source, dest, edited)
    except (kept_tags.UnreadableTags, OSError) as e:
        dest.unlink(missing_ok=True)
        raise TagWriteError(
            "the file's tags could not be kept",
            category=DISK_FULL_CATEGORY if is_disk_full(e) else None,
            is_final=isinstance(e, kept_tags.UnreadableTags) and _are_in_reach(source, dest),
        ) from e


def _require_readable(source: Path, dest: Path, options: ToolOptions) -> None:
    """Raises ``TagReadbackError``, ``dest`` removed, unless ``dest`` is a probe-able
    audio file (catches a silently corrupt remux). Field-level verification is
    intentionally light: ffmpeg normalizes some tag spellings, so this confirms
    probe-ability, not equality."""
    try:
        reprobed = _probe_for_write(dest, options)
    except ProbeUnavailable as e:
        dest.unlink(missing_ok=True)
        raise TagReadbackError("re-probe of written file failed") from e
    if reprobed is None:
        dest.unlink(missing_ok=True)
        raise TagReadbackError(
            "re-probe of written file failed", is_final=_are_in_reach(source, dest)
        )


def _blames_the_file(returncode: int | None) -> bool:
    """Whether a hash that failed did so by the file's content: a tool that ended
    well and named no audio, or an exit a tag write takes as such."""
    return returncode == 0 or (
        returncode is not None and exit_category(returncode) in CONTENT_FAILURES
    )


def _require_same_audio(source: Path, dest: Path, options: ToolOptions) -> None:
    """Raises ``TagWriteError``, ``dest`` removed, unless its audio packets are
    those of ``source``; neither is decoded. A check that did not come to its end
    proves nothing about either file: that error is not final."""
    try:
        written = audio_identity.hash_audio(dest, "copy", options=options)
        if written == audio_identity.hash_audio(source, "copy", options=options):
            return
        broken = True
    except CaptureFailed as e:
        broken = _blames_the_file(e.returncode)
    except (FfmpegError, OSError):
        broken = False
    dest.unlink(missing_ok=True)
    if not broken:
        raise TagWriteError("the written copy's audio could not be checked")
    raise TagWriteError(
        "the written copy does not hold the file's audio", is_final=_are_in_reach(source, dest)
    )


def write_metadata_tags(
    source: Path,
    dest: Path,
    tags: dict[str, str | None],
    *,
    unedited: Collection[str] = (),
    check_audio: bool = False,
    options: ToolOptions = NO_OPTIONS,
) -> None:
    """Copy ``source`` to ``dest`` with ``tags`` applied, audio bytes untouched.

    ``tags`` maps ffmpeg metadata keys to values; ``None`` (or "") clears the
    tag. Uses ``-map 0 -c copy -map_metadata 0`` so every stream — including the
    attached-pic cover-art stream — and every tag not named is preserved; the tags
    that ffmpeg leaves out of an M4A or MP3 file are put back. The tags of ``unedited``
    are the library's values of fields nobody edited: each is written only where the
    file says something else. A number keeps the total the file has after it ("5/12").
    Because the audio bytes are unchanged, the ``(uuid, quality)``-keyed encoded cache
    stays valid across an edit. Verifies by re-probing ``dest`` and, with ``check_audio``,
    by comparing both files' audio packets.
    Raises ``TagWriteError`` on any failure; ``dest`` is removed, so nothing is left behind.
    ``options.registry``/``options.job_id`` (both required together) allow a
    conversion job's tag-baking pass to be cancelled — see
    ``FfmpegProcessRegistry``; ``options.input_format`` forces an upload's demuxer.
    """
    tags = _tags_to_write(source, tags, unedited, options)
    cmd = [
        "ffmpeg",
        "-hide_banner",
        "-loglevel",
        "error",
        "-y",
        *thread_args(options),
        *ffmpeg_input_args(options.input_format),
        "-i",
        str(source),
        "-map",
        "0",
        "-c",
        "copy",
        "-map_metadata",
        "0",
    ]
    for key, value in tags.items():
        cmd += ["-metadata", f"{key}={value if value is not None else ''}"]
    if dest.suffix.lower() == ".m4a":
        cmd += ["-movflags", "+faststart"]  # A stream starts from the index: it goes first.
    cmd += thread_args(options)
    cmd.append(str(dest))

    try:
        run_ffmpeg(
            cmd,
            dest,
            timeout=scaled_timeout(source),
            options=options,
        )
    except FfmpegError as e:
        # The category only: ffmpeg's text names the file and the tag values.
        logger.warning("tag write failed: %s", describe_tool_error(e))
        raise TagWriteError(
            "tag write failed",
            category=e.category,
            is_final=e.category in CONTENT_FAILURES and _are_in_reach(source, dest),
        ) from e
    _put_back_tags(source, dest, tags.keys())
    _require_readable(source, dest, options)
    if check_audio:
        _require_same_audio(source, dest, options)


# TODO: Handle non printable characters in metadata (remember the
# UniBe@t thingy where there were windows /r/n invisible characters...)
# TODO: possible search database to see if artist/album already
# exists? and match capitalization? might be confusing...


class ProbeUnavailable(RuntimeError):
    """ffprobe could not answer now (missing, cannot start, timed out, killed,
    or an answer that could not be read)."""


_raise_if_unavailable: ContextVar[bool] = ContextVar("raise_if_unavailable", default=False)


@contextmanager
def probe_unavailable_raises() -> Iterator[None]:
    """Within this block ffprobe_for_metadata (so get_track_metadata) raises
    ProbeUnavailable when ffprobe cannot start, instead of returning None:
    environmental, not the file's own refusal."""
    token = _raise_if_unavailable.set(True)
    try:
        yield
    finally:
        _raise_if_unavailable.reset(token)


_tool_options: ContextVar[ToolOptions] = ContextVar("tool_options", default=NO_OPTIONS)


def _merged(outer: ToolOptions, inner: ToolOptions) -> ToolOptions:
    """``inner`` over ``outer``, field by field: a field ``inner`` leaves at its
    ``ToolOptions()`` default keeps the outer value."""
    given = {
        f.name: getattr(inner, f.name)
        for f in fields(ToolOptions)
        if getattr(inner, f.name) != getattr(NO_OPTIONS, f.name)
    }
    return replace(outer, **given)


@contextmanager
def tool_options(options: ToolOptions) -> Iterator[None]:
    """Within this block the probes below (ffprobe_for_metadata, the ingest
    quick check, extract_cover_art_bytes) run with ``options``: their ``held``,
    their kill registry (closing it at shutdown ends a probe without waiting
    out the bound) and ``low_priority``. Nested blocks merge: a field the inner
    value leaves at its default keeps the outer one. A context variable does not
    cross a thread start: a thread gets its options as a parameter."""
    token = _tool_options.set(_merged(_tool_options.get(), options))
    try:
        yield
    finally:
        _tool_options.reset(token)


@contextmanager
def probe_registration() -> Iterator[ToolOptions]:
    """The ``ToolOptions`` for one probe's ``run_capture``: the value set by
    ``tool_options`` under a fresh job id, forgotten afterwards; ``NO_OPTIONS``
    outside such a block."""
    current = _tool_options.get()
    if current == NO_OPTIONS:
        yield NO_OPTIONS
        return
    job_id = object()  # unique per call: concurrent probes never share a kill flag
    try:
        yield replace(current, job_id=job_id)
    finally:
        if current.registry is not None:
            current.registry.forget(job_id)


def probe_timeout(timeout: float | None) -> float:
    """The bound for one probe: ``timeout``, else the shared probe bound
    (read at call time)."""
    return audio_identity.PROBE_TIMEOUT_S if timeout is None else timeout


def _probe_unavailable(message: str, cause: BaseException | None = None) -> None:
    """Unreadable for now (environmental): raises inside
    probe_unavailable_raises, else None."""
    if _raise_if_unavailable.get():
        raise ProbeUnavailable(message) from cause
    return


def confirmed_probe[T](
    probe: Callable[[], T], file_path: Path, source: OpenedSource | None = None
) -> T:
    """``probe()``, asked again after a refusal (a false answer): ffprobe answers the same way
    when a read fails, so only a file that reads to its end, through the opened folder of
    ``source`` if given, and is refused again is refused. A file that left its path keeps the
    first answer, for the caller to see. Raises ``ProbeUnavailable`` when it cannot be read."""
    answer = probe()
    if answer:
        return answer
    opener = None if source is None else functools.partial(_open_in, source)
    try:
        with open(file_path, "rb", opener=opener) as f:
            while f.read(COPY_BLOCK_BYTES):
                pass
    except FileNotFoundError:
        return answer
    except OSError as e:
        raise ProbeUnavailable("the file could not be read") from e
    return answer if left_its_path(file_path, source) else probe()


def _open_in(source: OpenedSource, _path: str, flags: int) -> int:
    """An ``opener`` for ``open()``: the file by its name in its opened folder."""
    return os.open(source.name, flags | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=source.folder)


def get_track_metadata(file_path: Path, timeout: float | None = None) -> TrackMetaData | None:
    json_data = ffprobe_for_metadata(file_path, timeout=timeout)
    if json_data is None:
        return None
    metadata = build_track_metadata(json_data)
    if metadata is None:
        return None
    if metadata.is_empty():
        return None
    return metadata


def get_audio_bitrate_kbps(
    path: Path, timeout: float | None = None, *, options: ToolOptions = NO_OPTIONS
) -> int | None:
    """Return the audio stream's bitrate in kbps, or None on failure.

    Issues a targeted ffprobe query for only the bit_rate field — lighter than
    the full metadata probe. Returns None when ffprobe is unavailable, times
    out (bounded by ``timeout``, default the shared probe bound), the file has
    no audio stream, or the value cannot be parsed. Callers should treat None
    as "unknown" and proceed conservatively (e.g. allow transcoding).
    """
    try:
        result = run_capture(
            [
                "ffprobe",
                "-v",
                "quiet",
                "-select_streams",
                "a:0",
                "-show_entries",
                "stream=bit_rate",
                "-of",
                "default=noprint_wrappers=1:nokey=1",
                str(path),
            ],
            timeout_s=probe_timeout(timeout),
            max_stdout_bytes=SHORT_PROBE_MAX_STDOUT_BYTES,
            options=options,
        )
    except (FfmpegError, OSError):
        return None
    if result.returncode != 0:
        return None

    raw = result.stdout.decode("utf-8", errors="replace").strip()
    if not raw or raw == "N/A":
        return None
    try:
        return int(raw) // 1000
    except ValueError:
        return None


def ffprobe_for_metadata(
    file_path: Path, input_format: str | None = None, timeout: float | None = None
) -> dict | None:
    """ffprobe's JSON for ``file_path``, or None. Bounded by ``timeout``
    (default the shared probe bound). A tool that cannot start, a time-out, a
    kill by any signal, an overflowing, empty or garbled answer is unreadable for now
    (ProbeUnavailable inside probe_unavailable_raises, else None): startup
    recovery treats only a refusal as the file's own answer, so nothing it
    cannot prove reads as one. Any other non-zero exit is the file's own
    answer (None)."""
    try:
        with probe_registration() as registration:
            completed_process = run_capture(
                [
                    "ffprobe",
                    "-v",
                    "error",
                    "-hide_banner",
                    "-show_streams",
                    "-show_format",
                    "-of",
                    "json",
                    *ffmpeg_input_args(input_format),
                    str(file_path),
                ],
                timeout_s=probe_timeout(timeout),
                max_stdout_bytes=METADATA_PROBE_MAX_STDOUT_BYTES,
                options=registration,
            )
    except CaptureOverflow as e:
        return _probe_unavailable("ffprobe answered too much", e)
    except CaptureTimeout as e:
        return _probe_unavailable("ffprobe timed out", e)
    except FfmpegError as e:  # not found, or cannot start
        if e.category == NOT_FOUND:
            tell_operator("ffprobe not found")
        return _probe_unavailable(str(e), e)
    except OSError as e:  # setting up the pipes failed (e.g. EMFILE): cannot run now
        return _probe_unavailable(f"ffprobe cannot run: {e.strerror or type(e).__name__}", e)

    if completed_process.returncode < 0:
        # Killed by a signal (a stop, the OOM killer, a crash): says nothing
        # about the file. Startup recovery's content rule deletes a
        # leftover only on a refusal, so this must read as unknown there.
        return _probe_unavailable("ffprobe was killed")
    if completed_process.returncode != 0:
        return None

    try:
        return json.loads(completed_process.stdout.decode("utf-8", errors="replace"))
    except json.JSONDecodeError as e:
        return _probe_unavailable("ffprobe answered garbage", e)


def _format_tags(json_data: dict) -> dict[str, Any]:
    """The file's tags in ffprobe's answer, their names in lower case."""
    return {k.lower(): v for k, v in json_data.get("format", {}).get("tags", {}).items()}


def build_track_metadata(json_data: dict) -> TrackMetaData | None:
    format_tags = _format_tags(json_data)
    streams = json_data.get("streams", {})

    audio_stream = None
    has_album_art = False

    for raw_stream in streams:
        stream = {k.lower(): v for k, v in raw_stream.items()}
        stream_type = stream.get("codec_type")
        if stream_type == "audio":
            audio_stream = stream
            continue

        if stream.get("disposition", {}).get("attached_pic") == 1:
            has_album_art = True
            continue

    if audio_stream is None:
        return None

    metadata = TrackMetaData()

    codec = audio_stream.get("codec_name", None)
    if codec:
        codec = str(codec)

    metadata.codec = codec
    metadata.duration = _parse_float(audio_stream.get("duration"))
    # FLAC (and some other containers) carry no stream-level bit_rate; fall
    # back to format.bit_rate, which ffprobe derives from file size/duration
    # (so it includes embedded art -- a small overstatement beats not
    # knowing). Neither reported -> None ("unknown"), never a made-up 0.
    stream_bitrate = _bitrate_kbps(audio_stream.get("bit_rate"))
    metadata.bitrate_kbps = (
        stream_bitrate
        if stream_bitrate is not None
        else _bitrate_kbps(json_data.get("format", {}).get("bit_rate"))
    )
    metadata.sample_rate_hz = _parse_int(audio_stream.get("sample_rate"))
    metadata.channels = _parse_int(audio_stream.get("channels"))

    metadata.has_album_art = has_album_art

    if metadata.is_empty():
        return None

    for spec in EDIT_FIELD_SPECS:
        value = format_tags.get(spec.file_tag)
        if spec.value_type == "year":
            value = year_from_date(value)
        elif spec.value_type == "int":
            value = _parse_track_number(value)
        elif isinstance(value, str):
            value = value[:TAG_TEXT_MAX_CHARS]
        setattr(metadata, spec.key, value)

    return metadata


class CoverArtTooLarge(Exception):
    """The embedded picture is larger than COVER_ART_MAX_BYTES: it was read and
    proved unusable, unlike a tool failure or a time-out (which answer None)."""


def extract_cover_art_bytes(file_path: Path, input_format: str | None = None) -> bytes | None:
    """Extract embedded cover art from an audio file using ffmpeg.

    The picture's bytes; ``b""`` when ffmpeg ran cleanly and the file holds no
    picture; None when nobody could look (ffmpeg missing, failed or timed out,
    or the file could not be read)."""
    try:
        with probe_registration() as registration:
            result = run_capture(
                [
                    "ffmpeg",
                    *thread_args(registration),
                    *ffmpeg_input_args(input_format),
                    "-i",
                    str(file_path),
                    "-an",
                    "-vcodec",
                    "copy",
                    "-frames:v",
                    "1",
                    *thread_args(registration),
                    "-f",
                    "image2pipe",
                    "-",
                ],
                timeout_s=30,
                max_stdout_bytes=COVER_ART_MAX_BYTES,
                options=registration,
            )
    except CaptureOverflow:
        logger.warning(
            "embedded cover art not used: the picture is larger than %d bytes", COVER_ART_MAX_BYTES
        )
        raise CoverArtTooLarge() from None
    except (FfmpegError, OSError):
        return None

    if result.returncode != 0:
        return None
    return result.stdout


def _parse_float(value: object) -> float | None:
    try:
        # Reason: any value is tried; a TypeError for one float() refuses is caught below.
        parsed = float(value)  # pyright: ignore[reportArgumentType]
    except (TypeError, ValueError, OverflowError):
        return None
    return parsed if math.isfinite(parsed) else None


def _parse_int(value: object) -> int | None:
    try:
        # Reason: any value is tried; a TypeError for one int() refuses is caught below.
        return int(value)  # pyright: ignore[reportArgumentType]
    except (TypeError, ValueError, OverflowError):
        return None


def _bitrate_kbps(bit_rate: object) -> float | None:
    """ffprobe's bit_rate (bits/s, usually a string; may be missing or "N/A")
    in kbps, or None when it isn't reported or can't be parsed."""
    value = _parse_float(bit_rate)
    return value / 1000.0 if value is not None and value >= 0 else None


def _parse_track_number(track_val: object) -> int | None:
    """
    Best-effort parsing from ffprobe track tags.
    Common values: "1", "1/12", sometimes numeric. A number no track can have is unknown.
    """
    if isinstance(track_val, str):
        number = _parse_int(track_val.split("/")[0])
    else:
        number = track_val if isinstance(track_val, int) else None
    return number if number is not None and 0 <= number <= TAG_NUMBER_MAX else None
