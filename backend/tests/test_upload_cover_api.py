"""``GET …/items/{uuid}/cover`` gives the picture inside a staged file that waits
for review: read under an interactive pool slot with the input format the check of
the file found, under the limits of an import, and never stored. An item the
preview does not serve answers here as it does there."""

import contextlib
import errno
import itertools
from collections.abc import Callable, Iterator
from pathlib import Path
from typing import NoReturn

import pytest
from httpx import Response

from app.routers import uploads as uploads_router
from app.services import cover_art_manager, metadata, uploads
from app.services.ffmpeg_runner import CaptureOverflow, CaptureResult, CaptureTimeout
from app.services.work_pool import Slot, WorkLevel, WorkPool
from tests.cover_art_manager_fixtures import files_under
from tests.identity_worker_fixtures import sql
from tests.owned_database import add_test_user
from tests.rows import must
from tests.shared_app import SharedApp, restored_after, start_shared_app
from tests.tool_stand_ins import CaptureRunner
from tests.upload_commit_fixtures import ready_item
from tests.upload_recovery_fixtures import picture, png
from tests.upload_test_fixtures import ApiClient, UploadApi
from tests.upload_validation_fixtures import detected, item_row

UNKNOWN = "00000000-0000-4000-8000-0000000000ff"
NOT_FOUND = {
    "detail": {
        "error": "upload_item_not_found",
        "message": "Upload item not found.",
        "retryable": False,
    }
}
NO_COVER = {"detail": "Cover art not found"}
UNREAD = {
    "detail": {
        "error": "upload_cover_unread",
        "message": "The server could not read the picture in this file. Try again.",
        "retryable": True,
    }
}


class WatchedRunner(CaptureRunner):
    """Also records what the pool ran at each tool start, and runs ``meanwhile``
    while the tool works."""

    pool: WorkPool
    meanwhile: Callable[[], object] | None = None

    def __call__(self, cmd: list[str], **kwargs: object) -> CaptureResult:
        if self.meanwhile is not None:
            self.meanwhile()
        answer = super().__call__(cmd, **kwargs)
        self.calls[-1][1]["running"] = self.pool.snapshot().running[WorkLevel.INTERACTIVE]
        return answer


class Env(UploadApi):
    """The shared app with a pool of one slot of its own, and ffmpeg stood in for."""

    def __init__(self, client: ApiClient, patch: pytest.MonkeyPatch) -> None:
        super().__init__(client)
        self.patch = patch
        # Every reading of the clock is 5 s after the last: a bounded wait ends at once.
        self.pool = WorkPool(
            hard_maximum=1, base_budget=1, clock=itertools.count(step=5).__next__, stop_poll_s=0.01
        )
        patch.setattr(client.app.state, "work_pool", self.pool)
        self.tool_gives(CaptureResult(0, png(), ""))

    def tool_gives(self, answer: CaptureResult | BaseException) -> None:
        self.tool = WatchedRunner({"ffmpeg": answer})
        self.tool.pool = self.pool
        self.patch.setattr(metadata, "run_capture", self.tool)

    def ready(self, owner_id: int | None = None, **meta: object) -> dict:
        found = {**detected(), "has_album_art": True, **meta}
        return ready_item(self.db, self.root, owner_id=owner_id or self.admin, meta=found)

    def cover(self, item_uuid: str) -> Response:
        return self.client.get(f"/tracks/uploads/items/{item_uuid}/cover")

    def stored_art(self) -> tuple[list[dict], list[Path]]:
        folder = self.client.app.state.cover_art_manager.ctx.cover_art_dir
        return sql(self.db, "SELECT * FROM cover_arts"), files_under(folder)

    def on_acquire(self, before: Callable[[dict[str, object]], object]) -> None:
        """Run ``before`` with the arguments of each request for a slot."""
        real: Callable[..., Slot | None] = self.pool.acquire

        def acquire(level: WorkLevel, **kwargs: object) -> Slot | None:
            before(kwargs)
            return real(level, **kwargs)

        self.patch.setattr(self.pool, "acquire", acquire)


@pytest.fixture(scope="module")
def cover_app(tmp_path_factory: pytest.TempPathFactory) -> Iterator[SharedApp]:
    with contextlib.ExitStack() as stack:
        yield start_shared_app(stack, tmp_path_factory.mktemp("cover-app"))


@pytest.fixture
def env(cover_app: SharedApp, monkeypatch: pytest.MonkeyPatch) -> Iterator[Env]:
    with restored_after(cover_app) as client:
        env = Env(client, monkeypatch)
        yield env
        env.pool.close()


@pytest.mark.parametrize(
    "container, demuxer, image_format, mime",
    [
        ("flac", "flac", "PNG", "image/png"),
        ("mov,mp4,m4a,3gp,3g2,mj2", "mov", "JPEG", "image/jpeg"),
    ],
)
def test_the_picture_is_served_with_its_own_type_and_not_stored(
    env: Env, container: str, demuxer: str, image_format: str, mime: str
) -> None:
    staged = env.ready(container=container)
    before = item_row(env.db, staged), env.stored_art()
    data = picture(image_format)
    env.tool_gives(CaptureResult(0, data, ""))

    response = env.cover(staged["item_uuid"])

    assert (response.status_code, response.content) == (200, data)
    assert response.headers["content-type"] == mime
    assert response.headers["cache-control"] == "private, no-store"
    assert response.headers["x-content-type-options"] == "nosniff"
    [(cmd, call)] = env.tool.calls
    source = cmd.index("-i")
    assert cmd[source - 4 : source] == ["-protocol_whitelist", "file", "-f", demuxer]
    assert cmd[source + 1] == str(staged["source"])
    # The tool ran under the request's own slot, which is free again.
    assert (call["held"].source, call["held"].level) == ("upload_cover", WorkLevel.INTERACTIVE)
    assert call["running"] == 1
    assert env.pool.running == 0
    assert (item_row(env.db, staged), env.stored_art()) == before


@pytest.mark.parametrize(
    "answer",
    [
        CaptureResult(0, b"", ""),
        CaptureOverflow("ffmpeg stdout exceeded 16777216 bytes"),
        CaptureResult(0, b"not a picture", ""),
        CaptureResult(0, png()[: png().index(b"IDAT") + 8], ""),
        CaptureResult(0, picture("TGA"), ""),
    ],
    ids=["none", "too-many-bytes", "no-picture", "cut-short", "format-not-kept"],
)
def test_a_file_without_a_usable_picture_answers_404_and_the_item_stays(
    env: Env, answer: CaptureResult | BaseException
) -> None:
    staged = env.ready()
    before = item_row(env.db, staged)
    env.tool_gives(answer)

    response = env.cover(staged["item_uuid"])

    assert (response.status_code, response.json()) == (404, NO_COVER)
    assert len(env.tool.calls) == 1
    assert env.pool.running == 0
    assert item_row(env.db, staged) == before
    assert staged["source"].exists()


def test_a_file_known_to_have_no_picture_is_answered_without_a_wait_or_a_tool(env: Env) -> None:
    without = env.ready(has_album_art=False)
    unknown = env.ready(has_album_art=None)
    asked: list[dict[str, object]] = []

    with _held_slot(env):
        env.on_acquire(asked.append)
        response = env.cover(without["item_uuid"])

    assert (response.status_code, response.json()) == (404, NO_COVER)
    assert (asked, env.tool.calls) == ([], [])
    assert env.cover(unknown["item_uuid"]).status_code == 200


@pytest.mark.parametrize(
    "failure",
    [
        CaptureTimeout("ffmpeg timed out after 30 s"),
        CaptureResult(1, png(), "failed"),
        FileNotFoundError("ffmpeg"),
    ],
    ids=["timed-out", "tool-failed", "no-tool"],
)
def test_a_read_that_failed_is_answered_to_try_again_and_the_next_one_gives_the_picture(
    env: Env, failure: CaptureResult | BaseException
) -> None:
    staged = env.ready()
    env.tool_gives(failure)

    response = env.cover(staged["item_uuid"])

    assert (response.status_code, response.json()) == (503, UNREAD)
    assert env.pool.running == 0
    env.tool_gives(CaptureResult(0, png(), ""))
    again = env.cover(staged["item_uuid"])
    assert (again.status_code, again.content) == (200, png())


def test_a_picture_of_more_pixels_than_an_import_keeps_answers_404(env: Env) -> None:
    staged = env.ready()  # its picture has 16 x 16 pixels
    env.patch.setattr(cover_art_manager, "COVER_ART_MAX_PIXELS", 256)
    assert env.cover(staged["item_uuid"]).status_code == 200
    env.patch.setattr(cover_art_manager, "COVER_ART_MAX_PIXELS", 255)

    response = env.cover(staged["item_uuid"])

    assert (response.status_code, response.json()) == (404, NO_COVER)


@pytest.mark.parametrize("container", [None, "ogg", 5])
def test_without_a_known_input_format_the_file_is_not_opened(env: Env, container: object) -> None:
    staged = env.ready(container=container)

    response = env.cover(staged["item_uuid"])

    assert (response.status_code, response.json()) == (404, NO_COVER)
    assert env.tool.calls == []


def _of_another_account(env: Env, tmp_path: Path) -> str:
    return env.ready(owner_id=add_test_user(env.db, "sam"))["item_uuid"]


def _being_imported(env: Env, tmp_path: Path) -> str:
    staged = env.ready()
    _leave_the_review(env, staged)
    return staged["item_uuid"]


def _gone_from_the_disk(env: Env, tmp_path: Path) -> str:
    staged = env.ready()
    staged["source"].unlink()
    return staged["item_uuid"]


def _outside_the_uploads(env: Env, tmp_path: Path) -> str:
    staged = env.ready()
    outside = tmp_path / "secret.flac"
    outside.write_bytes(b"secret")
    sql(
        env.db,
        "UPDATE upload_items SET source_path = ? WHERE item_uuid = ?",
        (str(outside), staged["item_uuid"]),
    )
    return staged["item_uuid"]


def _leave_the_review(env: Env, staged: dict) -> None:
    sql(
        env.db,
        "UPDATE upload_items SET state = 'committing' WHERE item_uuid = ?",
        (staged["item_uuid"],),
    )


@pytest.mark.parametrize(
    "plant",
    [
        _of_another_account,
        lambda env, tmp_path: UNKNOWN,
        _being_imported,
        _gone_from_the_disk,
        _outside_the_uploads,
    ],
    ids=["foreign", "unknown", "not-in-review", "gone", "outside"],
)
def test_an_item_without_a_preview_answers_as_the_preview_even_on_a_busy_server(
    env: Env, tmp_path: Path, plant: Callable[[Env, Path], str]
) -> None:
    item_uuid = plant(env, tmp_path)

    with _held_slot(env):
        response = env.cover(item_uuid)

    preview = env.client.get(f"/tracks/uploads/items/{item_uuid}/preview")
    assert (response.status_code, response.json()) == (404, NOT_FOUND)
    assert (preview.status_code, preview.json()) == (404, NOT_FOUND)
    assert env.tool.calls == []


def _held_slot(env: Env) -> Slot:
    """The pool's one slot, taken by other interactive work."""
    return must(
        env.pool.acquire(WorkLevel.INTERACTIVE, source="conversion", should_stop=lambda: False)
    )


def test_an_item_that_leaves_the_review_during_the_wait_gives_no_picture(env: Env) -> None:
    staged = env.ready()
    env.on_acquire(lambda asked: _leave_the_review(env, staged))

    response = env.cover(staged["item_uuid"])

    assert (response.status_code, response.json()) == (404, NOT_FOUND)
    assert env.tool.calls == []
    assert env.pool.running == 0


@pytest.mark.parametrize(
    "ends",
    [
        _leave_the_review,
        lambda env, staged: staged["source"].unlink(),
    ],
    ids=["imported", "file-gone"],
)
def test_a_read_that_fails_because_the_review_ended_answers_not_found(
    env: Env, ends: Callable[[Env, dict], object]
) -> None:
    staged = env.ready()
    env.tool_gives(CaptureResult(1, b"", "No such file or directory"))
    env.tool.meanwhile = lambda: ends(env, staged)

    response = env.cover(staged["item_uuid"])

    assert (response.status_code, response.json()) == (404, NOT_FOUND)
    assert len(env.tool.calls) == 1
    assert env.pool.running == 0


def test_without_a_free_slot_in_time_the_answer_is_server_busy(env: Env) -> None:
    staged = env.ready()

    def bounded(asked: dict[str, object]) -> None:
        # Under the app's own limit of 10 s for one attempt; without a bound this would hang.
        assert isinstance(asked["timeout_s"], float) and 0 < asked["timeout_s"] <= 5

    with _held_slot(env):
        env.on_acquire(bounded)
        response = env.cover(staged["item_uuid"])

    assert response.status_code == 503
    assert (response.json()["detail"]["error"], response.headers["retry-after"]) == (
        "server_busy",
        "5",
    )
    assert env.tool.calls == []
    assert set(env.pool.snapshot().waiting.values()) == {0}
    assert env.cover(staged["item_uuid"]).status_code == 200  # the slot is free again


def test_a_picture_waits_for_its_slot_as_long_as_its_own_limit(env: Env) -> None:
    env.patch.setattr(uploads_router, "UPLOAD_COVER_WAIT_S", 3.5)
    waits: list[object] = []
    env.on_acquire(lambda asked: waits.append(asked["timeout_s"]))

    response = env.cover(env.ready()["item_uuid"])

    assert (response.status_code, waits) == (200, [3.5])


def test_the_tool_alone_opens_the_uploaded_file(env: Env) -> None:
    staged = env.ready()
    opened: list[object] = []

    def refuse(path: object, *args: object) -> NoReturn:
        opened.append(path)
        raise PermissionError(errno.EACCES, "refused", str(path))

    # The preview reads the file itself, so it cannot answer; the picture still can.
    env.patch.setattr(uploads, "open", refuse, raising=False)

    response = env.cover(staged["item_uuid"])
    preview = env.client.get(f"/tracks/uploads/items/{staged['item_uuid']}/preview")

    assert (response.status_code, response.content) == (200, png())
    assert (preview.status_code, preview.json()) == (404, NOT_FOUND)
    assert opened == [staged["source"]]


def test_an_unexpected_failure_of_the_read_gives_the_slot_back(env: Env) -> None:
    staged = env.ready()
    env.tool_gives(RuntimeError("the read broke"))

    with pytest.raises(RuntimeError, match="the read broke"):
        env.cover(staged["item_uuid"])

    assert env.pool.running == 0
    env.tool_gives(CaptureResult(0, png(), ""))
    assert env.cover(staged["item_uuid"]).status_code == 200
