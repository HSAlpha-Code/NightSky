"""Approximate the DECam DR10 South footprint at the native 0.25° brick scale.

The source tables and column definitions are at https://www.legacysurvey.org/dr10/files/ .
The bundled gzip starts with 721 little-endian uint16 counts of geometrical bricks,
one per declination row (from BRICKROW in survey-bricks.fits.gz). The remainder
contains one bit per BRICKID, starting at ID 1, least-significant bit first.
Set a bit if any g/r/i/z nexphist column in south/survey-bricks-dr10-south.fits.gz
has pixels in any positive-exposure bin (histogram indices 1 and above).
This includes partially imaged bricks. Check the rendered cutout for gaps.
"""
import gzip
import math
import struct
from functools import cache
from itertools import accumulate
from pathlib import Path


_DATA = Path(__file__).resolve().parents[1] / "data" / "catalogs" / "dr10_south_footprint.bin.gz"
_ROW_COUNTS = struct.Struct("<721H")


@cache
def _index():
    with gzip.open(_DATA, "rb") as src:
        row_counts = _ROW_COUNTS.unpack(src.read(_ROW_COUNTS.size))
        return tuple(accumulate(row_counts, initial=0)), src.read()


def covers(ra: float, dec: float) -> bool:
    """Whether the ICRS position in degrees lies in a brick with optical imaging."""
    if not math.isfinite(ra) or not -90 <= dec <= 90:
        return False
    offsets, bitmap = _index()
    row = math.floor((dec + 90.0) * 4 + 0.5)
    count = offsets[row + 1] - offsets[row]
    column = min(count - 1, math.floor((ra % 360.0) / 360.0 * count))
    index = offsets[row] + column
    return bool(bitmap[index // 8] & (1 << (index % 8)))
