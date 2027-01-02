"""The one refusal of a streaming quality the server does not know."""


def requested_quality(quality: str | None) -> str:
    """The canonical name of the quality a request asks for; none asked is
    "original". An unknown one is refused with 422."""
    raise NotImplementedError
