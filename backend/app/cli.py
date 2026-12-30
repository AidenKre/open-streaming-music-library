"""Admin CLI: ``uv run python -m app.cli users ...``."""

import argparse
import getpass
import json
import os
import sys
import time
from collections.abc import Callable, Sequence
from datetime import UTC, datetime
from pathlib import Path
from typing import Never, TextIO

from app.auth.passwords import AuthBusy, WeakPassword, hash_password, validate_password
from app.auth.usernames import username_key
from app.config import Settings
from app.core.byte_sizes import SizeTooSmall, format_bytes, parse_size
from app.core.instance_lock import InstanceLockHeld, acquire_instance_lock
from app.core.invariant import not_none
from app.core.sqlite_busy import is_sqlite_busy
from app.core.storage_limit import StorageLimitKind
from app.database import DatabaseError
from app.database.database import Database, server_database
from app.database.lastfm import (
    LastfmPurgeBusy,
    LastfmPurgeIncomplete,
)
from app.database.schema import (
    DatabaseMissing,
    DatabaseUnreadable,
    SchemaVersionRefused,
)
from app.services.disk_marks import overwrite_disk_marks
from app.services.library_check import (
    ReportNotWritten,
    ReportOutput,
    check_library,
    files_tracks_reach,
)
from app.services.user_delete import (
    RECORDED_ROOT_KEYS,
    DeletePaths,
    DeleteRefused,
    check_delete_guards,
    require_disk_marks,
    run_user_delete,
)
from app.services.work_monitor import (
    MONITOR_INTERVAL_S,
    SOURCE_LEVELS,
    STATUS_VERSION,
    WORK_STATUS_KEY,
)


class _UsageError(Exception):
    pass


class _Parser(argparse.ArgumentParser):
    def error(self, message: str) -> Never:
        raise _UsageError(self.format_usage() + f"app.cli: error: {message}")


def _build_parser() -> argparse.ArgumentParser:
    parser = _Parser(prog="app.cli", description="The OSML server's admin tool.")
    sub = parser.add_subparsers(dest="group", required=True, parser_class=_Parser)

    def command(group: "argparse._SubParsersAction[_Parser]", name: str, text: str) -> _Parser:
        return group.add_parser(name, help=text, description=text)

    users = command(sub, "users", "Manage user accounts.")
    cmds = users.add_subparsers(dest="command", required=True, parser_class=_Parser)
    command(
        cmds,
        "list",
        "List every user with their role, folder and track count. A limit that follows "
        "the default is shown with the value of STORAGE_LIMIT_DEFAULT_BYTES in this "
        "tool's settings; the running server uses a changed value only after a restart.",
    )
    for name, text in (
        ("reset-password", "Set a new password for a user and sign them out everywhere."),
        ("disable", "Stop a user from signing in and sign them out (their data stays)."),
        ("enable", "Let a disabled user sign in again."),
        ("delete", "Delete a user and all their data; the server must be stopped."),
    ):
        command(cmds, name, text).add_argument("name", help="the username")
    limit = command(
        cmds,
        "set-storage-limit",
        "Set a user's storage limit for uploads from the app: a size such as 200G, none, "
        "or default. Files in the user's import folder count toward it but are never "
        "refused for it. The default is STORAGE_LIMIT_DEFAULT_BYTES in this tool's "
        "settings; the running server uses a changed value only after a restart.",
    )
    limit.add_argument("name", help="the username")
    limit.add_argument("value", help="a size such as 200G")
    lastfm = command(sub, "lastfm", "Manage the Last.fm data of every user.")
    lastfm_cmds = lastfm.add_subparsers(dest="command", required=True, parser_class=_Parser)
    command(
        lastfm_cmds,
        "purge",
        "Delete every user's Last.fm connection and queued scrobbles; the server must be stopped.",
    )
    library = command(
        sub, "library", "Check users' music folders against their tracks, or mark the music disk."
    )
    library_cmds = library.add_subparsers(dest="command", required=True, parser_class=_Parser)
    command(
        library_cmds,
        "check",
        # The promise first, so help's line wrapping never splits it.
        "A report: it writes no library file and no database row, and runs beside "
        "the server. It lists the files no track uses, the tracks whose file is "
        "missing and what could not be read, for one user or every user.",
    ).add_argument("name", nargs="?", help="the username (default: every user)")
    command(
        library_cmds,
        "write-marks",
        "Write the disk marks again, after the music was moved to another disk on purpose; "
        "the server must be stopped. The server deletes no account while a mark is missing "
        "or different.",
    )
    work = command(sub, "work", "Look at the server's background work.")
    work_cmds = work.add_subparsers(dest="command", required=True, parser_class=_Parser)
    command(
        work_cmds,
        "status",
        "Print what waits in each background source, the budget and the age of the "
        "figures; it runs beside the server and writes nothing.",
    )
    return parser


# Commands that take the instance lock and refuse while another OSML process holds
# it, with what the refusal says was left undone.
_LOCKED_COMMANDS = {
    ("users", "delete"): "deleted",
    ("library", "write-marks"): "written",
    ("lastfm", "purge"): "purged",
}


_NO_CONFIRMATION = "No confirmation was read; nothing was deleted."
_NOT_A_LIMIT = (
    "Not a storage limit: '{value}'. Give a size such as 200G or 750M, none, or default. "
    "Nothing was changed."
)
_NO_ANSWER = "No answer was read at the prompt; the password was not changed."


def _ask(ask: Callable[[str], str], text: str) -> str | None:
    """The answer to one prompt, or None on Ctrl-C or end of input. Only around
    the prompts: every one comes before any write."""
    try:
        return ask(text)
    except (KeyboardInterrupt, EOFError):
        return None


def _iso(ts: int | None) -> str:
    if ts is None:
        return "-"
    return datetime.fromtimestamp(ts, UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _set_storage_limit(
    db: Database,
    user: dict,
    value: str,
    settings: Settings,
    out: TextIO,
    err: TextIO,
    typed_name: str,
) -> int:
    """Store the user's own limit: a size, none, or default. Everything is checked
    before the write."""
    kind, nbytes = StorageLimitKind.BYTES, None
    if value.strip().lower() == "default":
        kind = StorageLimitKind.DEFAULT
    else:
        try:
            nbytes = parse_size(value)
        except ValueError as exc:
            if isinstance(exc, SizeTooSmall):
                print(
                    "A limit of zero would refuse every upload. Give a size, none for no "
                    "limit, or default. Nothing was changed.",
                    file=err,
                )
            else:
                print(_NOT_A_LIMIT.format(value=value), file=err)
            return 2
        if nbytes is None:
            kind = StorageLimitKind.NONE
    try:
        changed = db.set_storage_limit(kind, nbytes, owner_id=user["id"])
    except DatabaseError as exc:
        if is_sqlite_busy(exc):
            print(
                f"The database is busy ({exc}); nothing was changed. Run the command again.",
                file=err,
            )
        else:
            print(f"The database could not be written ({exc}); nothing was changed.", file=err)
        return 1
    if not changed:
        print(f"No user named '{typed_name}'", file=err)
        return 1
    default = settings.storage_limit_default_bytes
    try:
        usage = db.owner_usage(owner_id=user["id"], default_limit_bytes=default)
    except DatabaseError as exc:
        print(
            f"{user['username']}: the limit was changed; the usage could not be read now ({exc}).",
            file=out,
        )
        return 0
    limit = "none" if usage.limit_bytes is None else format_bytes(usage.limit_bytes)
    if usage.limit_kind is StorageLimitKind.DEFAULT:
        limit += " (default)"
    # owner_usage always reads the three sums.
    unknown = not_none(usage.sizes_unknown, "sizes_unknown")
    known = not_none(usage.library_known, "library_known")
    counted = not_none(usage.counted, "counted")
    if unknown > 0:
        tracks = "1 track" if unknown == 1 else f"{unknown} tracks"
        library = f"at least {format_bytes(known)} in the library ({tracks} of unknown size)"
    else:
        library = f"{format_bytes(known)} in the library"
    print(
        f"{user['username']}: limit {limit}, {library}, {format_bytes(counted)} waiting",
        file=out,
    )
    return 0


_NO_FIGURES = (
    "No figures yet: the server has not measured its work since this database was created."
)


def _stored_work_status(db: Database, err: TextIO) -> tuple[dict | None, bool]:
    """The work monitor's stored value: (value, True), (None, True) when there is none
    (or it is of another format), (None, False) when it could not be read."""
    try:
        raw = db.read_setting(WORK_STATUS_KEY)
    except (DatabaseError, OSError) as exc:
        print(f"could not read the stored figures ({exc})", file=err)
        return None, False
    if not raw:
        return None, True
    try:
        value = json.loads(raw)
        if value["v"] != STATUS_VERSION:
            return None, True
        int(value["taken_at"])
        if not isinstance(value["sources"], dict):
            return None, True
    except (ValueError, KeyError, TypeError):
        return None, True
    return value, True


def _or_unknown(value: object, fmt: str = "{}") -> str:
    return "unknown" if value is None else fmt.format(value)


def _work_status(db: Database, out: TextIO, err: TextIO) -> int:
    status, readable = _stored_work_status(db, err)
    if not readable:
        return 1
    if status is None:
        print(_NO_FIGURES, file=out)
        return 0
    taken_at = int(status["taken_at"])
    # The day's figures are the monitor's, as its warning printed them; a value stored
    # without them reads as unknown.
    finished_24h = status.get("finished_24h") or {}
    change_24h = status.get("change_24h") or {}
    for source, level in SOURCE_LEVELS:
        figure = status["sources"].get(source, {}).get(level)
        if figure is None:  # identity is absent while its worker is off
            continue
        change = change_24h.get(f"{source}/{level}")
        finished = finished_24h.get(f"{source}/{level}")
        oldest = figure["oldest_age_s"]
        line = (
            f"work backlog: source={source} level={level} waiting={figure['waiting']} "
            f"oldest_age_s={_or_unknown(oldest)} "
            f"change_24h={_or_unknown(change, '{:+d}')} "
            f"finished_24h={_or_unknown(finished)} "
            f"budget_now={status['budget']} budget_zero_s_24h={status['budget_zero_s_24h']}"
        )
        if source == "identity":
            layers = status["sources"]["identity"]["layers"]
            line += (
                f" exact={layers['exact']} fingerprint={layers['fingerprint']}"
                f" match={layers['match']}"
            )
        print(line, file=out)
    age = max(0, int(time.time()) - taken_at)
    # Missing, or None (a fixed pool measures no load): unknown.
    print(
        f"budget={status['budget']} base={_or_unknown(status.get('base_budget'))} "
        f"playback={_or_unknown(status.get('playback'))} "
        f"other_load={_or_unknown(status.get('other_load'), '{:.1f}')} "
        f"hard_maximum={status['hard_maximum']} taken_s_ago={age}",
        file=out,
    )
    if age > 3 * MONITOR_INTERVAL_S:
        print(
            f"The figures are {age} s old: the server may not be running, or its work monitor "
            "could not measure (see the server's log).",
            file=out,
        )
    return 0


def _list(db: Database, settings: Settings, out: TextIO) -> int:
    print(
        "id\tusername\trole\tfolder\tcreated\tdisabled\tdeleting\ttracks\tlibrary_bytes"
        "\tlibrary_sizes_unknown\twaiting_bytes\tlimit_bytes\tlimit_source",
        file=out,
    )
    for u in db.list_users():
        usage = db.owner_usage(
            owner_id=u["id"], default_limit_bytes=settings.storage_limit_default_bytes
        )
        limit = "none" if usage.limit_bytes is None else usage.limit_bytes
        source = "default" if usage.limit_kind is StorageLimitKind.DEFAULT else "user"
        role = "master-admin" if u["is_master_admin"] else "admin" if u["is_admin"] else "user"
        print(
            "\t".join(
                str(v)
                for v in (
                    u["id"],
                    u["username"],
                    role,
                    u["library_folder"],
                    _iso(u["created_at"]),
                    _iso(u["disabled_at"]),
                    _iso(u["deleting_at"]),
                    u["track_count"],
                    usage.library_known,
                    usage.sizes_unknown,
                    usage.counted,
                    limit,
                    source,
                )
            ),
            file=out,
        )
    return 0


def main(
    argv: Sequence[str] | None = None,
    *,
    settings: Settings | None = None,
    out: TextIO | None = None,
    err: TextIO | None = None,
    prompt: Callable[[str], str] = getpass.getpass,
    confirm: Callable[[str], str] = input,
) -> int:
    stdout: TextIO = out if out is not None else sys.stdout
    stderr: TextIO = err if err is not None else sys.stderr
    try:
        args = _build_parser().parse_args(argv)
    except _UsageError as exc:
        print(exc, file=stderr)
        return 2
    except SystemExit as exc:  # --help
        return exc.code if isinstance(exc.code, int) else 0
    if settings is None:
        settings = _load_settings(stderr)
        if settings is None:
            return 2
    lock = None
    if (args.group, args.command) in _LOCKED_COMMANDS:
        # Read-only schema check first: nothing is created for a wrong data dir.
        if not _schema_ok(server_database(settings.app_data_dir), stderr):
            return 1
        lock_path = Path(settings.app_data_dir).resolve() / "osml.lock"
        try:
            lock = acquire_instance_lock(Path(settings.app_data_dir))
        except InstanceLockHeld:
            print(
                f"Another OSML process is using this data folder (it holds {lock_path}): a "
                "running server, or an admin command that is still working. Stop it or wait "
                "for it to finish, then run the command again; nothing was "
                f"{_LOCKED_COMMANDS[(args.group, args.command)]}.",
                file=stderr,
            )
            return 1
    try:
        return _run(args, settings, stdout, stderr, prompt, confirm)
    finally:
        if lock is not None:
            lock.release()


def _load_settings(err: TextIO) -> Settings | None:
    """The server's settings, or None after one line naming each refused one."""
    from pydantic import ValidationError

    try:
        return Settings()
    except ValidationError as exc:
        # A rule over the whole model has no setting in its location; its
        # message names the settings it compares.
        refused = "; ".join(
            (f"{'.'.join(str(p) for p in e['loc']).upper()}: " if e["loc"] else "")
            + e["msg"].removeprefix("Value error, ").replace("\n", " ")
            for e in exc.errors()
        )
        print(f"The settings are refused, so nothing was done. {refused}", file=err)
        return None


def _schema_ok(db: Database, err: TextIO) -> bool:
    try:
        db.require_current_schema()
    except (DatabaseMissing, SchemaVersionRefused, DatabaseUnreadable) as exc:
        print(str(exc), file=err)
        return False
    except KeyboardInterrupt:  # it runs before anything else in every command
        print("Stopped before anything was done.", file=err)
        return False
    return True


def _folder_bytes(folder: Path) -> int:
    total = 0
    for dirpath, _dirs, files in os.walk(folder, followlinks=False):
        for name in files:
            path = os.path.join(dirpath, name)
            if not os.path.islink(path):
                try:
                    total += os.path.getsize(path)
                except FileNotFoundError:  # removed while the walk ran
                    continue
    return total


def _roots_match_server(
    db: Database, settings: Settings, err: TextIO, *, ending: str = "nothing was deleted"
) -> bool:
    """Fails closed: recorded roots that cannot be read or parsed refuse the
    delete. Nothing recorded at all (the server never started) proceeds."""
    for key in RECORDED_ROOT_KEYS:
        try:
            recorded = db.read_setting(key)
        except (DatabaseError, OSError) as exc:
            print(
                f"could not read the server's recorded folders ({exc}); {ending}",
                file=err,
            )
            return False
        if recorded is None:
            continue
        try:
            if not recorded or "\0" in recorded or not Path(recorded).is_absolute():
                raise ValueError("not an absolute path")
            server_side = Path(recorded).resolve()
        except (ValueError, OSError) as exc:
            print(
                f"could not read the server's recorded folders: {key} is {recorded!r} "
                f"({exc}); {ending}",
                file=err,
            )
            return False
        mine = Path(getattr(settings, key)).resolve()
        if server_side != mine:
            print(
                f"{key} differs from the server's: the server uses {recorded}, "
                f"this command resolved {mine}; run it with the server's environment",
                file=err,
            )
            return False
    return True


def _delete(
    db: Database,
    user: dict,
    settings: Settings,
    out: TextIO,
    err: TextIO,
    confirm: Callable[[str], str],
) -> int:
    name = user["username"]
    if not _roots_match_server(db, settings, err):
        return 1
    paths = DeletePaths.from_settings(settings)
    try:
        require_disk_marks(db, paths)
        listing = db.list_users()
        others = [u for u in db.list_user_folders() if u["id"] != user["id"]]
        in_use = not db.import_folder_removed(user["id"])
        check_delete_guards(user, paths, others=others, import_folder=in_use)
        tracks = next(u["track_count"] for u in listing if u["id"] == user["id"])
        folder = paths.music_library_dir / user["library_folder"]
        print(f"{name}: {tracks} tracks, {_folder_bytes(folder)} bytes in {folder}", file=out)
        answer = _ask(confirm, f"Type the username ({name}) to delete it and all its data: ")
        if answer is None:
            print(_NO_CONFIRMATION, file=err)
            return 1
        if answer != name:
            print("Confirmation did not match; nothing was deleted.", file=err)
            return 1
        run_user_delete(db, user["id"], paths)
    except DeleteRefused as exc:
        print(str(exc), file=err)
        return 1
    except OSError as exc:
        print(
            f"Could not finish deleting {name}: {exc}; fix it and run users delete again",
            file=err,
        )
        return 1
    print(f"Deleted {name} and all their data.", file=out)
    return 0


def _lastfm_purge(db: Database, out: TextIO, err: TextIO, confirm: Callable[[str], str]) -> int:
    answer = _ask(
        confirm, "Type purge to delete every user's Last.fm connection and queued scrobbles: "
    )
    if answer is None:
        print(_NO_CONFIRMATION, file=err)
        return 1
    if answer != "purge":
        print("Confirmation did not match; nothing was deleted.", file=err)
        return 1
    try:
        connections, outbox = db.purge_lastfm_data()
    except LastfmPurgeIncomplete:
        print(
            "Deleted the Last.fm rows, but could not compact the database file "
            "(another program may have it open, or the disk may be full); "
            "fix that and run lastfm purge again.",
            file=err,
        )
        return 1
    except LastfmPurgeBusy:
        print(
            "Nothing was deleted: another program is writing to the database; "
            "close it and run lastfm purge again.",
            file=err,
        )
        return 1
    print(
        f"Purged Last.fm data: {connections} connections and {outbox} queued scrobbles "
        "deleted; the database file was compacted.",
        file=out,
    )
    return 0


def _library_check(
    db: Database, settings: Settings, name: str | None, out: TextIO, err: TextIO
) -> int:
    """Read-only; runs beside the server. Findings are not an error; a user not
    checked in full (not checked, or something unreadable) is: exit 1. It
    never ends in a traceback: Ctrl-C, a database error and an output that
    cannot be written each end it in one line on ``err`` (a closed pipe in
    none)."""
    try:
        if not _roots_match_server(db, settings, err, ending="nothing was checked"):
            return 1
        return _check_users(db, settings, name, ReportOutput(out), err)
    except KeyboardInterrupt:
        print("The check was stopped.", file=err)
        return 1
    except DatabaseError as exc:  # its text holds no path
        print(
            f"The check stopped: the database could not be read ({exc}); run library check again.",
            file=err,
        )
        return 1
    except ReportNotWritten as exc:
        if isinstance(exc.error, BrokenPipeError):  # the reader went away (`| head`)
            if out is sys.stdout:  # so the flush at exit is silent too
                os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
            return 1
        reason = exc.error.strerror or type(exc.error).__name__
        print(f"The check stopped: the report could not be written ({reason}).", file=err)
        return 1


def _check_users(
    db: Database, settings: Settings, name: str | None, out: ReportOutput, err: TextIO
) -> int:
    if name is None:
        everyone = db.list_user_folders()
        users = sorted(everyone, key=lambda u: u["id"])
    else:
        user = db.get_user_by_username_key(username_key(name))
        if user is None:
            print(f"No user named '{name}'", file=err)
            return 1
        users = [user]
        everyone = db.list_user_folders()
    out.write(
        "The library is read while the server runs: a file imported or removed "
        "during the check may be listed; run the check again before acting on a "
        "finding.\n"
    )
    # Every user's tracks, once, before any walk: a file any of them reaches,
    # directly or through symbolic links, is never listed as unused.
    reached = files_tracks_reach(db, settings, everyone, users)
    if reached is None:  # once per run, no name and no path
        out.write(
            "Files no track uses are not listed in this run: a track's path could "
            "not be followed (a link loop, or a folder that cannot be read).\n"
        )
    in_full = True
    for user in users:  # one user not checked does not stop the others
        in_full = check_library(db, settings, user, out, reached) and in_full
    out.flush()  # a closed pipe shows here, not at exit
    return 0 if in_full else 1


def _write_marks(db: Database, settings: Settings, out: TextIO, err: TextIO) -> int:
    if not _roots_match_server(db, settings, err, ending="nothing was written"):
        return 1
    music, imports = Path(settings.music_library_dir), Path(settings.user_import_dir)
    try:
        overwrite_disk_marks(db, music, imports)
    except (DatabaseError, OSError) as exc:
        print(
            f"The marks could not be written ({exc}). The server deletes no account while "
            "they do not match; fix it and run library write-marks again.",
            file=err,
        )
        return 1
    print(f"Wrote new disk marks in {music} and {imports}.", file=out)
    return 0


def _library(
    args: argparse.Namespace, db: Database, settings: Settings, out: TextIO, err: TextIO
) -> int:
    if args.command == "write-marks":
        return _write_marks(db, settings, out, err)
    return _library_check(db, settings, args.name, out, err)


def _run(
    args: argparse.Namespace,
    settings: Settings,
    out: TextIO,
    err: TextIO,
    prompt: Callable[[str], str],
    confirm: Callable[[str], str],
) -> int:
    db = server_database(settings.app_data_dir)
    if not _schema_ok(db, err):
        return 1
    if args.group == "lastfm":
        return _lastfm_purge(db, out, err, confirm)
    if args.group == "library":
        return _library(args, db, settings, out, err)
    if args.group == "work":
        return _work_status(db, out, err)
    if args.command == "list":
        return _list(db, settings, out)
    user = db.get_user_by_username_key(username_key(args.name))
    if user is None:
        print(f"No user named '{args.name}'", file=err)
        return 1
    name = user["username"]
    if user["is_master_admin"] and args.command != "set-storage-limit":
        print(f"{name} is the master admin; it is managed through .env", file=err)
        return 1
    if user["deleting_at"] is not None and args.command != "delete":
        print(f"{name} is being deleted; run `users delete {name}` to finish", file=err)
        return 1
    now = int(time.time())
    if args.command == "set-storage-limit":
        return _set_storage_limit(db, user, args.value, settings, out, err, args.name)
    if args.command in ("disable", "enable"):
        db.set_user_disabled(user["id"], args.command == "disable", now)
        print(f"{name} {args.command}d", file=out)
        return 0
    if args.command == "reset-password":
        password = _ask(prompt, "New password: ")
        repeated = None if password is None else _ask(prompt, "Repeat new password: ")
        if password is None or repeated is None:
            print(_NO_ANSWER, file=err)
            return 1
        if password != repeated:
            print("Passwords do not match", file=err)
            return 1
        try:
            password_hash = hash_password(settings, validate_password(password))
        except WeakPassword as exc:
            print(str(exc), file=err)
            return 1
        except AuthBusy:
            print("Password hashing is busy; try again", file=err)
            return 1
        db.set_password_hash_and_revoke_sessions(user["id"], password_hash, now)
        print(f"Password reset for {name}; their sessions were revoked", file=out)
        return 0
    return _delete(db, user, settings, out, err, confirm)


if __name__ == "__main__":
    sys.exit(main())
