from pathlib import Path
from typing import Literal, Never, Self, cast

from pydantic import Field, SecretStr, ValidationError, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

from app.core.byte_sizes import parse_size

# The settings file, relative to the working directory: Settings reads it, and
# start-up warns when it is readable by group or others.
ENV_FILE = ".env"


class Settings(BaseSettings):
    # Project directories
    import_dir: Path = Path("./import")
    user_import_dir: Path = Path("./import-users")
    music_library_dir: Path = Path("./music")
    app_data_dir: Path = Path("./data")

    # Feature flags
    enable_file_watcher: bool = True
    enable_upload_commit_worker: bool = (
        True  # prepares accepted upload commits; off leaves them committing
    )
    enable_upload_validation_worker: bool = (
        True  # probes and duplicate-checks received uploads; off leaves them validating
    )
    enable_upload_janitor: bool = (
        True  # periodically expires and cleans staged uploads; off leaves them until the next start
    )
    # seconds between periodic janitor passes
    upload_janitor_interval_s: int = Field(default=3600, ge=1)
    upload_stage_expiry_s: int = Field(
        default=7 * 86400, ge=1
    )  # an unconfirmed staged item expires after this long without progress
    # after the server was not running for this long,
    # nothing expires until it has run this long again
    upload_stage_expiry_grace_s: int = Field(default=86400, ge=0)
    upload_retention_s: int = Field(
        default=30 * 86400, ge=1
    )  # ended batch and item records are pruned after this long
    library_delete_enabled: bool = (
        False  # operator switch for server-side library delete; off hides it and refuses it
    )
    # executes accepted server deletion jobs; off leaves them pending until a start with it on
    enable_deletion_worker: bool = True
    # runs the batch edits accepted for the background; off leaves them waiting
    enable_batch_edit_worker: bool = True
    deletion_janitor_interval_s: int = Field(
        default=3600, ge=1
    )  # seconds between the deletion worker's retries of pending committed clean-ups
    enable_identity_worker: bool = (
        True  # background audio-identity scan; off stops identity backfill and recompute
    )
    # test seam, not an operator setting (off silently queues listens without sending); listed in
    # the operator guide only to say: leave it on
    enable_lastfm_sender: bool = True

    # Encoded tracks cache (used for transcoded streams)
    encoded_cache_size_gb: float = Field(default=5.0, gt=0, allow_inf_nan=False)
    # Playback prefetch threads; unset means min(4, the work pool's hard maximum).
    encoded_cache_prefetch_workers: int | None = Field(default=None, ge=1)
    prefetch_lookahead: int = 20

    # Default streaming quality preset. The master admin's user_settings value
    # (default_streaming_quality) takes precedence at runtime; this env value is
    # its first-boot seed and the fallback when the stored value is invalid.
    default_streaming_quality: str = "original"

    # Master admin, created at first startup from the environment.
    osml_admin_username: str | None = None
    osml_admin_password: SecretStr | None = None
    osml_admin_password_file: Path | None = None
    # Removable signup valves.
    osml_signup_enabled: bool = True
    osml_max_users: int = Field(default=25, ge=0)
    # Test-only: cheap argon2 parameters. Never enable in production.
    osml_insecure_fast_password_hashing: bool = False

    # Last.fm: loose types, no validators, so a typo never stops Settings();
    # app.services.lastfm_config.resolve_lastfm_config checks them.
    lastfm_enabled: str | None = None
    lastfm_api_key: SecretStr | None = None
    lastfm_api_secret: SecretStr | None = None
    lastfm_credential_key: SecretStr | None = None
    lastfm_api_key_file: str | None = None
    lastfm_api_secret_file: str | None = None
    lastfm_credential_key_file: str | None = None
    lastfm_settle_delay_s: str | None = None
    lastfm_min_request_gap_s: str | None = None
    lastfm_app_name: str | None = None
    osml_insecure_lastfm_api_url: str | None = None

    # Fingerprinter selection: auto = fpcalc or none (the ffmpeg chromaprint
    # backend is not built, so "ffmpeg" means no fingerprinting). fpcalc_path is used
    # verbatim as the executable path, so it is deliberately not resolved.
    audio_fingerprint_backend: Literal["auto", "fpcalc", "ffmpeg", "off"] = "auto"
    fpcalc_path: Path | None = None
    fpcalc_timeout_s: float = Field(default=60.0, gt=0)

    # Fingerprint matcher. Counts are fingerprint items, not
    # seconds: fpcalc 1.6.2 gives about 8.08 items per second, less a fixed
    # edge loss of about 21 items (221 items for 30 s, 948 for 120 s), so 120 items
    # ~ 17 s and 24 items ~ 3.0 s. fp_max_offset is searched both around 0 and
    # around the offset the two durations imply.
    # Thresholds and window were validated on 2026-11-17 on 1,111 compared
    # tracks of one Creative Commons catalogue (MTG-Jamendo, mono ~100 kbps MP3).
    # No unrelated pair scored above 0.591, 0.11 below 0.70. That is a zero
    # count: its 95 % bound still allows about 1 false pair per 1,000 tracks in a
    # 10,000-track library. Known cost of 0.70: about 1 vocal/instrumental pair
    # per 1,000 tracks shows as possible. The 7 s window raises the share of
    # the 2,480 core test copies found at 0.70 from 87.0 % to 99.9 % (lead-ins,
    # cut starts and tails of 3.5-6 s), for 63 % more pairs compared. Not
    # covered: about a third of copies 0.5 % faster or slower and most at 1 %; a
    # copy with a longer lead-in but an earlier ending, which only a wider
    # fp_max_offset finds (the second range sits at the offset the length
    # difference implies); differences beyond the window. Re-tune with
    # backend/scripts/identity_tuning.py. Env vars are FP_*.
    fp_max_offset: int = Field(default=24, ge=0)
    fp_min_overlap: int = Field(default=120, ge=1)
    fp_min_items: int = Field(default=120, ge=1)
    # Fraction of unique top-14-bit keys below which a print is low_information.
    fp_min_diversity: float = Field(default=0.15, ge=0, le=1)
    # The score is 1 - BER, raised to 8 - 7*D when the less diverse print's
    # compare2 diversity D is below 1 (fewer than about half distinct coarse
    # keys). So 0.90 / 0.70 mean BER <= 0.10 / <= 0.30 without that penalty,
    # and about BER <= 0.031 / <= 0.100 at the low-information cutoff
    # (exponent 3.38).
    fp_strong: float = Field(default=0.90, gt=0, le=1)
    fp_possible: float = Field(default=0.70, gt=0, le=1)
    fp_duration_tolerance_s: float = Field(default=7.0, ge=0)
    fp_duration_tolerance_frac: float = Field(default=0.02, ge=0)

    # Upload limits. Advertised and enforced only through
    # services/upload_limits.effective_upload_limits, which applies the caps.
    upload_max_files_per_batch: int = Field(default=100, ge=1)
    # Optional per-file limit; unset means no file is refused for its size.
    upload_max_file_bytes: int | None = Field(default=None, ge=1)
    upload_max_batch_bytes: int = Field(default=2 * 1024**3, ge=1)
    # The one archive rule, for uploaded ZIPs and import-folder archives alike
    # (services/upload_zip.archive_limits): only the bomb guards.
    archive_max_entries: int = Field(default=100_000, ge=1)
    archive_max_compression_ratio: int = Field(default=100, ge=1)
    # Transfers at once from one sign-in; the count lives in services/transfer_count.
    upload_max_receives_per_device: int = Field(default=4, ge=1)
    # Server-internal free-disk floor for the storage ledger; not advertised.
    storage_free_space_floor_bytes: int = Field(default=256 * 1024**2, ge=0)

    # On top of that floor: what pre-encoding leaves free, so that uploads still fit once
    # it has stopped.
    pre_encode_free_space_reserve_bytes: int = Field(default=5 * 1024**3, ge=1024**3)

    # Each user's storage limit unless they have their own: bytes, 200G, 1.5T, or none for
    # no limit (core/byte_sizes.parse_size; zero or nonsense stops the start). A change
    # needs a restart.
    storage_limit_default_bytes: int | None = 107374182400

    # Work pool. None means the default: the usable cores for the hard maximum,
    # the hard maximum minus one (at least 1) for the base budget. A value above
    # the hard maximum is clamped at start, with a warning (services/work_budget).
    work_pool_max_slots: int | None = Field(default=None, ge=1)
    work_pool_slots: int | None = Field(default=None, ge=1)
    # The budget follows playback and the machine's load (services/work_pool);
    # off keeps it at the base budget.
    work_pool_adaptive: bool = True
    # The age at which the oldest waiting job of a source counts as stuck, per level
    # (services/work_monitor): the operator's WARNING.
    work_backlog_interactive_age_s: int = Field(default=900, ge=60)
    work_backlog_bulk_age_s: int = Field(default=86_400, ge=60)
    work_backlog_maintenance_age_s: int = Field(default=604_800, ge=60)

    model_config = SettingsConfigDict(
        env_file=ENV_FILE, env_file_encoding="utf-8", validate_default=True
    )

    @property
    def pre_encode_free_space_floor_bytes(self) -> int:
        return self.storage_free_space_floor_bytes + self.pre_encode_free_space_reserve_bytes

    @model_validator(mode="after")
    def _fingerprint_thresholds_consistent(self) -> Self:
        if self.fp_possible > self.fp_strong:
            raise ValueError("fp_possible must be <= fp_strong")
        if self.fp_min_overlap > self.fp_min_items:
            raise ValueError("fp_min_overlap must be <= fp_min_items")
        return self

    @field_validator("storage_limit_default_bytes", mode="before")
    @classmethod
    def _storage_limit_is_a_size(cls, value: object) -> object:
        if value is None or isinstance(value, bool):
            return value
        if isinstance(value, int):
            value = str(value)
        if not isinstance(value, str):
            return value
        return parse_size(value)

    @field_validator("osml_admin_password_file", "fpcalc_path", mode="before")
    @classmethod
    def _empty_path_is_unset(cls, value: object) -> object:
        if isinstance(value, str) and not value.strip():
            return None
        return value

    # Absolute at load, so stored file paths and journal paths are always
    # absolute and recovery's string compares stay valid.
    @field_validator("import_dir", "music_library_dir", "app_data_dir", "user_import_dir")
    @classmethod
    def _absolute(cls, value: Path) -> Path:
        return value.expanduser().resolve()


class _RefusedSettings:
    """What ``settings`` is when the environment holds a value ``Settings`` refuses.
    Importing this module must not raise (the admin tool names the setting in one
    line and still prints its ``--help``); the server's first read of any setting
    raises the original ``ValidationError``, so it still refuses to start."""

    def __init__(self, error: ValidationError) -> None:
        object.__setattr__(self, "_error", error)

    def __getattr__(self, name: str) -> Never:
        raise object.__getattribute__(self, "_error")


def _load_settings() -> Settings:
    try:
        return Settings()
    except ValidationError as exc:
        # A stand-in that raises the error on the first read of any setting.
        return cast(Settings, _RefusedSettings(exc))


settings = _load_settings()
