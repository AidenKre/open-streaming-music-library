// The server's own sentence for a music folder or file it may not read. The
// app shows the server's message where the server sends one; this copy is
// held for the places that keep only a stored code (an upload item's error
// code), so they read the same words.

/// The code an upload item carries when its import met a permission refusal.
const libraryPermissionDeniedCode = 'permission_refused';

/// The server's sentence for that refusal, word for word.
const libraryPermissionText =
    "The server doesn't have permission to read this music. The server's "
    'admin needs to fix it.';
