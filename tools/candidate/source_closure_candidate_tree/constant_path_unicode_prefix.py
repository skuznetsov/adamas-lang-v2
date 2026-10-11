"""Unicode constant-prefix check derived from pinned Crystal category tables.

Derived and modified as Python from the pinned Crystal Unicode category tables.

Regenerate with tools/candidate/generate_constant_path_unicode_prefix.py; see docs/CONSTANT_PATH_UNICODE_PREFIX.md.
"""
# Copyright 2012-2026 Manas Technology Solutions.
# SPDX-License-Identifier: Apache-2.0 WITH Swift-exception. See tools/candidate/licenses/crystal/NOTICE.md, Apache-2.0.txt, and Swift-exception.txt.
from bisect import bisect_right

PINNED_CRYSTAL_COMMIT = '73ea5c2b1bc3b3ac0ba400aa9da77af96f63d6ef'
PINNED_CRYSTAL_TREE = '730a7bb495489de56f9d9681e2f6fbcf86d64794'
UNICODE_VERSION = '17.0.0'
UNICODE_CR_SHA256 = '9fec8d7f4133318a99292f5ee9adf215d611a12532858754801111def2404606'
UNICODE_DATA_CR_SHA256 = '240abca769cc02e085542ef77c50d4de83409fc161737dac34a6f4a799b4bd13'

# Crystal's tuples encode inclusive endpoints and a membership stride.
_LU_RANGES = (
    (65, 90, 1),
    (192, 214, 1),
    (216, 222, 1),
    (256, 310, 2),
    (313, 327, 2),
    (330, 376, 2),
    (377, 381, 2),
    (385, 386, 1),
    (388, 390, 2),
    (391, 393, 2),
    (394, 395, 1),
    (398, 401, 1),
    (403, 404, 1),
    (406, 408, 1),
    (412, 413, 1),
    (415, 416, 1),
    (418, 422, 2),
    (423, 425, 2),
    (428, 430, 2),
    (431, 433, 2),
    (434, 435, 1),
    (437, 439, 2),
    (440, 444, 4),
    (452, 461, 3),
    (463, 475, 2),
    (478, 494, 2),
    (497, 500, 3),
    (502, 504, 1),
    (506, 562, 2),
    (570, 571, 1),
    (573, 574, 1),
    (577, 579, 2),
    (580, 582, 1),
    (584, 590, 2),
    (880, 882, 2),
    (886, 895, 9),
    (902, 904, 2),
    (905, 906, 1),
    (908, 910, 2),
    (911, 913, 2),
    (914, 929, 1),
    (931, 939, 1),
    (975, 978, 3),
    (979, 980, 1),
    (984, 1006, 2),
    (1012, 1015, 3),
    (1017, 1018, 1),
    (1021, 1071, 1),
    (1120, 1152, 2),
    (1162, 1216, 2),
    (1217, 1229, 2),
    (1232, 1326, 2),
    (1329, 1366, 1),
    (4256, 4293, 1),
    (4295, 4301, 6),
    (5024, 5109, 1),
    (7305, 7312, 7),
    (7313, 7354, 1),
    (7357, 7359, 1),
    (7680, 7828, 2),
    (7838, 7934, 2),
    (7944, 7951, 1),
    (7960, 7965, 1),
    (7976, 7983, 1),
    (7992, 7999, 1),
    (8008, 8013, 1),
    (8025, 8031, 2),
    (8040, 8047, 1),
    (8120, 8123, 1),
    (8136, 8139, 1),
    (8152, 8155, 1),
    (8168, 8172, 1),
    (8184, 8187, 1),
    (8450, 8455, 5),
    (8459, 8461, 1),
    (8464, 8466, 1),
    (8469, 8473, 4),
    (8474, 8477, 1),
    (8484, 8490, 2),
    (8491, 8493, 1),
    (8496, 8499, 1),
    (8510, 8511, 1),
    (8517, 8579, 62),
    (11264, 11311, 1),
    (11360, 11362, 2),
    (11363, 11364, 1),
    (11367, 11373, 2),
    (11374, 11376, 1),
    (11378, 11381, 3),
    (11390, 11392, 1),
    (11394, 11490, 2),
    (11499, 11501, 2),
    (11506, 42560, 31054),
    (42562, 42604, 2),
    (42624, 42650, 2),
    (42786, 42798, 2),
    (42802, 42862, 2),
    (42873, 42877, 2),
    (42878, 42886, 2),
    (42891, 42893, 2),
    (42896, 42898, 2),
    (42902, 42922, 2),
    (42923, 42926, 1),
    (42928, 42932, 1),
    (42934, 42948, 2),
    (42949, 42951, 1),
    (42953, 42955, 2),
    (42956, 42972, 2),
    (42997, 65313, 22316),
    (65314, 65338, 1),
    (66560, 66599, 1),
    (66736, 66771, 1),
    (66928, 66938, 1),
    (66940, 66954, 1),
    (66956, 66962, 1),
    (66964, 66965, 1),
    (68736, 68786, 1),
    (68944, 68965, 1),
    (71840, 71871, 1),
    (93760, 93791, 1),
    (93856, 93880, 1),
    (119808, 119833, 1),
    (119860, 119885, 1),
    (119912, 119937, 1),
    (119964, 119966, 2),
    (119967, 119973, 3),
    (119974, 119977, 3),
    (119978, 119980, 1),
    (119982, 119989, 1),
    (120016, 120041, 1),
    (120068, 120069, 1),
    (120071, 120074, 1),
    (120077, 120084, 1),
    (120086, 120092, 1),
    (120120, 120121, 1),
    (120123, 120126, 1),
    (120128, 120132, 1),
    (120134, 120138, 4),
    (120139, 120144, 1),
    (120172, 120197, 1),
    (120224, 120249, 1),
    (120276, 120301, 1),
    (120328, 120353, 1),
    (120380, 120405, 1),
    (120432, 120457, 1),
    (120488, 120512, 1),
    (120546, 120570, 1),
    (120604, 120628, 1),
    (120662, 120686, 1),
    (120720, 120744, 1),
    (120778, 125184, 4406),
    (125185, 125217, 1),
)
_LT_RANGES = (
    (453, 459, 3),
    (498, 8072, 7574),
    (8073, 8079, 1),
    (8088, 8095, 1),
    (8104, 8111, 1),
    (8124, 8140, 16),
    (8188, 8188, 1),
)
_LU_STARTS = tuple(row[0] for row in _LU_RANGES)
_LT_STARTS = tuple(row[0] for row in _LT_RANGES)


def _contains(codepoint: int, ranges: tuple[tuple[int, int, int], ...], starts: tuple[int, ...]) -> bool:
    index = bisect_right(starts, codepoint) - 1
    if index < 0:
        return False
    first, last, stride = ranges[index]
    return codepoint <= last and (codepoint - first) % stride == 0


def valid_constant_prefix(codepoint: int) -> bool:
    """Return whether *codepoint* is Unicode General_Category Lu or Lt.

    This mirrors Crystal 1.21.1's Unicode.uppercase?/titlecase? category
    predicates, not host-Python `str.isupper()` or host unicodedata.
    """
    if isinstance(codepoint, bool) or not isinstance(codepoint, int):
        return False
    if not 0 <= codepoint <= 0x10FFFF:
        return False
    return _contains(codepoint, _LU_RANGES, _LU_STARTS) or _contains(codepoint, _LT_RANGES, _LT_STARTS)
