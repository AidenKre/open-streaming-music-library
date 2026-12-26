from pydantic import BaseModel


class ChangeStreamAnswer(BaseModel):
    """What every answer about changes says of the server's own past."""

    # The mark of the server's current run. The client stores it with the revision
    # it has read up to and sends both with its next question.
    startMark: str
    # The mark the client sent is not in the database: the server was restored from
    # a copy older than that run. The answer then holds no changes.
    restored: bool
