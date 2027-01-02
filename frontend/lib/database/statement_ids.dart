/// The most ids one SQL statement binds. SQLite limits the variables of a
/// statement, to 999 in its strictest build, so a longer list of ids is spread
/// over several statements.
const idsPerStatement = 500;
