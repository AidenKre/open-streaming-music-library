"""The names of the storage ledger's purposes (``storage_reservations.purpose``).

A leaf: it imports nothing from the app, so the database names a purpose at
its top. ``app/services/storage_ledger.py`` also offers these names to its
importers.
"""

CONVERSION = "conversion"
UPLOAD_RECEIVE = "upload_receive"
UPLOAD_SOURCE = "upload_source"
UPLOAD_WORK_RESERVE = "upload_work_reserve"
UPLOAD_WORK = "upload_work"
UPLOAD_EXPAND = "upload_expand"
IMPORT_UNPACK = "import_unpack"  # also an uploaded ZIP's blocks beyond its declared bytes
TAG_WRITE = "tag_write"

# Every purpose named above; the purpose CHECK of ``storage_reservations`` lists the same names.
ALL_PURPOSES = tuple(value for name, value in vars().items()
                     if name.isupper() and isinstance(value, str))

# What counts toward the owner's storage limit, and what already exists on the disk.
COUNTED_FOR_OWNER = (UPLOAD_RECEIVE, UPLOAD_SOURCE, UPLOAD_EXPAND)
ON_DISK = (UPLOAD_SOURCE, UPLOAD_WORK)
