"""Reading the catalog: the change stream the app syncs from, cover art and the
audio stream."""

from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, Path, Query, Request
from fastapi.responses import FileResponse, PlainTextResponse, StreamingResponse

from app.core.api_errors import cover_art_not_found
from app.core.byte_range import ranged_file_response
from app.core.media_types import CODEC_MIME, COVER_ART_MIME, MIME_EXTENSION
from app.core.operator_log import operator_logger
from app.core.sqlite_busy import is_sqlite_busy
from app.core.sqlite_limits import SQLITE_INTEGER_MAX
from app.library import Library, current_library, music_disk_away_error
from app.models import ChangeEntry, ClientTrack, GetChangesResponse
from app.models.change_stream import ChangeStreamAnswer
from app.routers.start_marks import compare_start_mark
from app.services import normalize_quality
from app.services.track_source import (
    TrackFileMissing,
    TrackSourceError,
    open_track_source,
)

router = APIRouter()


@router.get("/changes", response_model=GetChangesResponse)
def get_changes(
    after_revision: int = Query(0, ge=0, le=SQLITE_INTEGER_MAX),
    limit: int = Query(500, ge=1, le=1000),
    library: Library = Depends(current_library),
    server: ChangeStreamAnswer = Depends(compare_start_mark),
) -> GetChangesResponse | PlainTextResponse:
    """Revision-based incremental sync. Returns ordered upsert/delete entries
    with ``revision > after_revision``; the client persists the last applied
    entry's revision and pages until ``nextCursor`` is null. ``after_revision=0``
    is a full resync. An entry's revision is its place in the stream, not the
    revision of the track inside it (see ``ChangeEntry``). A server restored
    since the client's last question answers with ``restored`` and no entries."""
    try:
        changes, latest_revision, next_cursor = library.get_changes(
            after_revision=after_revision, limit=limit
        )
    except Exception as exc:
        # A busy database reaches the server's 503 handler; any other fault is
        # answered here.
        if is_sqlite_busy(exc):
            raise
        operator_logger.error(
            "change stream read failed after revision %s: %s",
            after_revision,
            type(exc).__name__,
        )
        return PlainTextResponse("Internal Server Error", status_code=500)

    entries = [
        ChangeEntry(
            type=change.type,
            revision=change.revision,
            uuid_id=change.uuid_id,
            track=(
                ClientTrack.from_track(track=change.track) if change.track is not None else None
            ),
        )
        for change in changes
    ]

    return GetChangesResponse(
        changes=[] if server.restored else entries,
        nextCursor=None if server.restored else next_cursor,
        latestRevision=latest_revision,
        startMark=server.startMark,
        restored=server.restored,
    )


@router.get("/cover_art/{cover_art_id}")
def get_cover_art(
    request: Request,
    cover_art_id: int = Path(..., le=SQLITE_INTEGER_MAX),
    size: int | None = Query(None),
    library: Library = Depends(current_library),
) -> FileResponse:
    """The stored picture, or with ``size`` its JPEG thumbnail
    (``THUMBNAIL_SIZES``; any other size is 422)."""
    art = library.get_owned_cover_art(cover_art_id)
    cover_art_manager = request.app.state.cover_art_manager
    path = None if art is None else cover_art_manager.path_of(art)
    if path is None or not path.exists():
        raise cover_art_not_found()
    if size is not None:
        try:
            thumbnail = cover_art_manager.get_thumbnail(cover_art_id, size)
        except ValueError as exc:
            raise HTTPException(status_code=422, detail="Unsupported thumbnail size") from exc
        if thumbnail is None:
            raise cover_art_not_found()
        if thumbnail != path:
            return FileResponse(
                thumbnail,
                media_type="image/jpeg",
                headers={"Cache-Control": "private, max-age=31536000, immutable"},
            )
    media_type = COVER_ART_MIME.get(path.suffix.lower(), "image/jpeg")
    return FileResponse(
        path,
        media_type=media_type,
        # The full picture standing in for a thumbnail must not be kept as one. The app's
        # cache stores every answer, and asks again only for one with no-cache.
        headers={
            "Cache-Control": (
                "private, max-age=31536000, immutable" if size is None else "no-store, no-cache"
            )
        },
    )


@router.get("/tracks/{uuid_id:uuid}/stream")
def stream_track(
    uuid_id: UUID,
    request: Request,
    quality: str | None = None,
    v: int | None = Query(None, ge=1, description="The track's file_version; refused when old"),
    library: Library = Depends(current_library),
) -> StreamingResponse:
    track_uuid = str(uuid_id)
    CHUNK_SIZE = 1024 * 1024
    try:
        quality_canonical = normalize_quality(quality)
    except ValueError as e:
        raise HTTPException(
            status_code=422,
            detail=f"Unsupported quality preset: {quality}",
        ) from e

    try:
        opened = open_track_source(
            library,
            track_uuid,
            quality_canonical,
            coordinator=request.app.state.encoder_coordinator,
            track_locks=request.app.state.track_locks,
            version=v,
        )
    except TrackSourceError as exc:
        if isinstance(exc, TrackFileMissing) and not request.app.state.music_disk_there:
            raise music_disk_away_error(retryable=True) from exc
        raise exc.http() from exc
    track = opened.track
    encode_result = opened.encode
    file_path = encode_result.path

    # Use audio/mp4 only when we actually transcoded; for passthrough (including
    # ORIGINAL_QUALITY and bitrate-based passthrough) use the source codec's type
    # so the MIME header always matches what is actually being served.
    if encode_result.transcoded:
        media_type = "audio/mp4"
    else:
        media_type = CODEC_MIME.get(
            track.metadata.codec or "", f"audio/{track.metadata.codec or 'octet-stream'}"
        )

    # For passthrough/original responses, the source's own file extension is
    # a better fallback than the literal string "audio" when the codec is not
    # in [MIME_EXTENSION] (e.g. opus, vorbis) — that name is what the client
    # would have got had it downloaded the source directly.
    extension = MIME_EXTENSION.get(media_type)
    if extension is None:
        source_suffix = file_path.suffix.lstrip(".").lower() if not encode_result.transcoded else ""
        extension = source_suffix or "audio"

    # Codec + revision of what is actually served, so a client that saves the
    # bytes can record exactly what it has (the revision is read before the
    # encode, so a conversion landing mid-request errs toward "stale").
    # X-Audio-Bitrate-Kbps is omitted when the bitrate is unknown, so the
    # client records "unknown" rather than a fabricated 0.
    extra_headers = {
        **(
            {"X-Audio-Bitrate-Kbps": str(encode_result.bitrate_kbps)}
            if encode_result.bitrate_kbps is not None
            else {}
        ),
        "X-Audio-Extension": extension,
        "X-Audio-Codec": "aac" if encode_result.transcoded else (track.metadata.codec or ""),
        "X-Track-Revision": str(track.revision),
    }

    return ranged_file_response(
        opened.file,
        media_type=media_type,
        range_header=request.headers.get("range"),
        headers=extra_headers,
        chunk_size=CHUNK_SIZE,
    )
