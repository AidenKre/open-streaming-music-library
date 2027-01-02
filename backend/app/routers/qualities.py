"""The one refusal of a streaming quality the server does not know."""

from fastapi import HTTPException

from app.services import normalize_quality


def requested_quality(quality: str | None) -> str:
    """The canonical name of the quality a request asks for; none asked is
    "original". An unknown one is refused with 422."""
    try:
        return normalize_quality(quality)
    except ValueError as e:
        raise HTTPException(
            status_code=422,
            detail=f"Unsupported quality preset: {quality}",
        ) from e
