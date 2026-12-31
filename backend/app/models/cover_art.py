from pydantic import BaseModel


class CoverArt(BaseModel):
    id: int
    sha256: str
    phash: str
    phash_prefix: str
    # Its file in the folder of covers, which moves with the data folder.
    file_name: str
