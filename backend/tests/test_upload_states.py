"""The named upload state sets (``app/core/upload_states.py``) name only states
the schema allows. ``init.sql`` is the schema's one description (version 1),
so the allowed list is read from its ``CHECK`` on ``upload_items.state``."""

import re

import pytest

from app.core.upload_states import (
    CANCELLABLE,
    COMPLETED_STATES,
    ENDED_STATES,
    EXPIRABLE_STATES,
    SOURCE_RELEASE_STATES,
    STAGED_MATCH_STATES,
    HoldReason,
)
from tests.schema_fixtures import INIT_SQL, allowed_upload_item_states

SETS = {
    "CANCELLABLE": CANCELLABLE,
    "COMPLETED_STATES": COMPLETED_STATES,
    "ENDED_STATES": ENDED_STATES,
    "EXPIRABLE_STATES": EXPIRABLE_STATES,
    "SOURCE_RELEASE_STATES": SOURCE_RELEASE_STATES,
    "STAGED_MATCH_STATES": STAGED_MATCH_STATES,
}


def test_the_schema_list_is_read() -> None:
    # Guards the parser: a few states every upload passes through.
    assert {
        "allocated",
        "receiving",
        "validating",
        "imported",
        "cancelled",
    } <= allowed_upload_item_states()


@pytest.mark.parametrize("name", sorted(SETS))
def test_each_set_names_only_states_the_schema_allows(name: str) -> None:
    states = SETS[name]
    assert states, name
    assert len(set(states)) == len(states), f"{name} repeats a state"
    assert set(states) <= allowed_upload_item_states(), set(states) - allowed_upload_item_states()


def test_the_release_set_is_the_ended_states_and_a_failed_item() -> None:
    assert (*ENDED_STATES, "failed") == SOURCE_RELEASE_STATES


def test_a_staged_match_is_compared_and_shown_only_while_its_upload_has_not_ended() -> None:
    # The validation worker compares a new upload with the other items in
    # STAGED_MATCH_STATES, and the duplicate report shows such a match as
    # available: nothing can be imported from an upload that has ended.
    assert not set(STAGED_MATCH_STATES) & set(ENDED_STATES)


def _allowed_hold_reasons() -> set[str]:
    sql = INIT_SQL.read_text()
    table = re.search(r"CREATE TABLE IF NOT EXISTS upload_items \((.*?)\n\);", sql, re.S)
    assert table is not None, "upload_items is not in init.sql"
    check = re.search(
        r"^\s*hold_reason\s+TEXT CHECK \(hold_reason IS NULL OR hold_reason IN \(([^)]*)\)\)",
        table.group(1),
        re.M,
    )
    assert check is not None, "upload_items.hold_reason has no CHECK list"
    return set(re.findall(r"'([a-z_]+)'", check.group(1)))


def test_the_hold_reasons_are_exactly_the_schemas_allowed_values() -> None:
    assert {reason.value for reason in HoldReason} == _allowed_hold_reasons()
    assert HoldReason.NEEDS_TAGS == "needs_tags"
    assert HoldReason.CHECK_INCOMPLETE == "check_incomplete"
    assert HoldReason.IMPORT_FAILED == "import_failed"
    assert HoldReason.SAME_AUDIO_OTHER_TAGS == "same_audio_other_tags"
