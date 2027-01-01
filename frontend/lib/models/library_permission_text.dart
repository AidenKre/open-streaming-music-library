// The server's own sentence for a music folder or file it may not read. The
// app shows the server's message where the server sends one; this copy is
// held for the places that keep only a code, so they read the same words.

/// The code of a permission refusal by the server's file system.
const libraryPermissionDeniedCode = 'permission_refused';

/// The code (503) that any route of the person's library may answer with before
/// it looks at the request.
const libraryFolderUnusableCode = 'library_folder_unusable';

/// The server's sentence for a music folder or file it may not read, word for
/// word.
const libraryPermissionText =
    "The server doesn't have permission to read this music. The server's "
    'admin needs to fix it.';
