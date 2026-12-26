/// The server's file of a track: its number, which counts the files the track
/// has had, and its codec. Each is null when it is not known.
typedef ServerFile = ({int? version, String? codec});
