"""The sentences a conversion job stores. No imports, so start-up recovery can use them
without loading the conversion module."""

TRACK_CHANGED_ERROR = "The track changed after the conversion was asked for. The original was kept."
AUDIO_CHECK_STOPPED_ERROR = (
    "Conversion stopped before its audio check finished, so the original was kept."
)
AUDIO_UNREADABLE_ERROR = (
    "Conversion stopped: the converted audio could not be read back, so the original was kept."
)
AUDIO_MISMATCH_ERROR = (
    "Conversion stopped: the converted audio did not match the original, so the original was kept."
)
AUDIO_UNVERIFIED_ERROR = (
    "Conversion stopped: the converted audio could not be verified against "
    "the original, so the original was kept."
)
SOURCE_DAMAGED_ERROR = (
    "Conversion stopped: the original has damaged audio, so it was not converted."
)
# What a job says when it failed for a reason the server has no sentence for.
# Such a job never committed (only a queued or running job is marked failed), so
# the original is still the track's file.
CONVERSION_FAILED_ERROR = "The conversion failed. The original was kept."
TRACK_DELETING_ERROR = "This track is being deleted, so it was not converted."
MASTER_MISSING_ERROR = "The track's file is missing on the server, so it was not converted."
TRACK_GONE_ERROR = "This track no longer exists, so it was not converted."
OUTSIDE_LIBRARY_ERROR = "This track's file is outside the library folder, so it was not converted."
# The places a job's run refuses, each with the sentence that is true for it: the
# track's own file (OUTSIDE_LIBRARY_ERROR), the name the converted file would
# take, and the owner's library folder.
DESTINATION_OUTSIDE_ERROR = (
    "The place the converted file would go is outside the library folder, "
    "so the track was not converted."
)
# A library folder that leads outside the music folder; a refused one stores the
# permission sentence.
LIBRARY_FOLDER_ERROR = (
    "This account's library folder is not usable, so the track was not converted."
)
# The failures of the run's own steps; in each the original was kept.
PROBE_FAILED_ERROR = (
    "Conversion stopped: the converted file could not be read after it was written, "
    "so the original was kept."
)
TAG_WRITE_FAILED_ERROR = (
    "Conversion stopped: the tags could not be written to the converted file, "
    "so the original was kept."
)
WRITE_FAILED_ERROR = (
    "Conversion stopped: the converted file could not be written to disk, so the original was kept."
)
PLACEMENT_FAILED_ERROR = (
    "Conversion stopped: the converted file could not be put in place, so the original was kept."
)
TARGET_FILE_TAKEN_ERROR = (
    "A file already exists where the converted file would go, so the track was not converted."
)
TARGET_TRACK_TAKEN_ERROR = (
    "Another track is recorded where the converted file would go, so the track was not converted."
)
UNFINISHED_OPERATION_ERROR = (
    "This track had an unfinished file operation that the server had not settled "
    "when the conversion ran, so it was not converted."
)
INTERRUPTED_ERROR = "Interrupted by a server restart."
CONVERSION_DISK_FULL_ERROR = (
    "The server's disk is full. The conversion stopped and the original was kept."
)
# A same-file swap that was refused is taken back once: the conversion fails and
# says to convert again.
SWAP_REFUSED_ERROR = (
    "The converted file could not replace the original, so the original was kept. Convert it again."
)
# Only when that could not be taken back: the committed conversion and
# its journal row stay, and every start reads the row again: it settles the job
# from what it finds, or keeps the row (the rename may or may not have happened,
# and may be refused again).
SWAP_PENDING_ERROR = (
    "The conversion could not be finished. The server checks this track at its next start."
)
ALREADY_IN_FORMAT_ERROR = (
    "The track is already in this format. Converting it again at this bitrate cannot improve it."
)
CUT_SHORT_ERROR = (
    "Conversion stopped: the converted file was shorter than the original, "
    "so the original was kept."
)
FILE_CHANGED_ERROR = (
    "The track's file changed on the server during the conversion, so it was not converted."
)
