"""A print that gave up for an unknown duration is tried again at a start after
ffmpeg changed, since the duration can come from an ffmpeg decode.
"""

from app.services.identity_worker import reconcile_audio_identity
from tests.database_fixtures import OwnedTestDatabase
from tests.identity_worker_fixtures import DIGEST_A, add_track, identity
from tests.rows import must

TOOLS = "ffmpeg 9.0.2; fpcalc 1.6.2"
ALG = "chromaprint-2"
EXACT_CURRENT = {
    "exact_state": "current",
    "exact_kind": "pcm_sha256",
    "exact_digest": DIGEST_A,
    "match_state": "current",
    "tool_versions": TOOLS,
}
GAVE_UP = {
    **EXACT_CURRENT,
    "fp_state": "failed",
    "fp_algorithm": ALG,
    "attempts": 4,
    "failure_reason": "duration_unknown",
}


def _fp(db: OwnedTestDatabase, uuid_id: str) -> tuple[str, int, int | None, str | None]:
    row = must(identity(db, uuid_id))
    return (row["fp_state"], row["attempts"], row["next_attempt_at"], row["failure_reason"])


def _reconcile_tools(db: OwnedTestDatabase, tools: str) -> None:
    reconcile_audio_identity(
        db, tool_versions=tools, fingerprinter_present=True, fingerprint_algorithm=ALG
    )


def test_a_start_tries_an_unknown_duration_again_only_after_an_ffmpeg_change(
    db: OwnedTestDatabase,
) -> None:
    # A failed print is otherwise retried only when fpcalc changes (per layer),
    # but its duration now also comes from an ffmpeg decode.
    older_ffmpeg = {**GAVE_UP, "tool_versions": "ffmpeg 9.0.1; fpcalc 1.6.2"}
    changed = add_track(db, "/m/a.flac", identity=older_ffmpeg)
    same = add_track(db, "/m/b.flac", identity=GAVE_UP)

    _reconcile_tools(db, TOOLS)

    assert _fp(db, changed) == ("pending", 0, None, None)
    assert _fp(db, same) == ("failed", 4, None, "duration_unknown")


def test_an_ffmpeg_change_alone_still_keeps_other_failed_prints(db: OwnedTestDatabase) -> None:
    uuid_id = add_track(
        db,
        "/m/a.flac",
        identity={
            **GAVE_UP,
            "failure_reason": "decode_error",
            "tool_versions": "ffmpeg 9.0.1; fpcalc 1.6.2",
        },
    )

    _reconcile_tools(db, TOOLS)

    assert _fp(db, uuid_id) == ("failed", 4, None, "decode_error")
