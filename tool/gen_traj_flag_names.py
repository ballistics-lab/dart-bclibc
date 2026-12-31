#!/usr/bin/env python3
"""Generates test/data/traj_flag_names.json: `TrajFlag.name(v)` of py_ballisticcalc (the spec) for v in 0..63, for
test/trajectory_data_test.dart.  The names come from the `py-ballisticcalc` submodule of this repository, never from this package.

    python3 -I tool/gen_traj_flag_names.py py-ballisticcalc test/data/traj_flag_names.json

(`-I` ignores PYTHONPATH; the first argument is put on sys.path.  Needs a Python >= 3.11 with `typing_extensions`.)
"""

import json
import sys

sys.path.insert(0, sys.argv[1])

from py_ballisticcalc.trajectory_data import TrajFlag  # noqa: E402

with open(sys.argv[2], "w") as f:
    json.dump({str(v): TrajFlag.name(v) for v in range(64)}, f, indent=1)
    f.write("\n")
