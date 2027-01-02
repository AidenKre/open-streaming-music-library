"""What a conversion reads of ffprobe's answer for its source."""

from app.core.media_types import is_lossy
from app.services.transcoder import SourceAudioParams

_INT_SAMPLE_FMT_BITS = {"u8": 8, "u8p": 8, "s16": 16, "s16p": 16, "s32": 32, "s32p": 32}


def audio_stream_count(raw: dict | None) -> int:
    return sum(
        1
        for st in (raw or {}).get("streams", [])
        if {k.lower(): v for k, v in st.items()}.get("codec_type") == "audio"
    )


def source_params_from_probe(
    raw: dict | None, source_codec: str | None
) -> SourceAudioParams | None:
    """Source rate/channels/bit depth to mirror onto a lossless target.
    A lossy source has no meaningful bit depth -- it decodes to float -- so
    it gets 16-bit, the standard for a lossless copy of lossy audio."""
    if raw is None:
        return None
    for raw_stream in raw.get("streams", []):
        stream = {k.lower(): v for k, v in raw_stream.items()}
        if stream.get("codec_type") != "audio":
            continue
        raw_bits = str(stream.get("bits_per_raw_sample", ""))
        if source_codec is not None and is_lossy(source_codec):
            bits: int | None = 16
        elif raw_bits.isdigit() and int(raw_bits) > 0:
            bits = int(raw_bits)
        else:
            bits = _INT_SAMPLE_FMT_BITS.get(str(stream.get("sample_fmt", "")))
        sample_rate = str(stream.get("sample_rate", ""))
        channels = stream.get("channels")
        return SourceAudioParams(
            bits_per_sample=bits,
            sample_rate_hz=int(sample_rate) if sample_rate.isdigit() else None,
            channels=channels if isinstance(channels, int) and channels > 0 else None,
        )
    return None
