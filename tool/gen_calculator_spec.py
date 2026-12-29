#!/usr/bin/env python3
"""Generates test/data/calculator_spec.json: Python-spec numbers for test/calculator_e2e_test.dart.

The numbers come from the pure-Python engines of py_ballisticcalc (the `py-ballisticcalc` submodule of this repository),
never from this package: for euler, rk4 and verlet the engine of that name with its default step; for the adaptive
methods (rkck, dopri, tsitouras), which the spec has no engine for, the RK4 engine at cStepMultiplier = 0.25 (the oracle
of bclibc's convergence fixture, see bclibc/tests/convergence/README.md).  The shots are NOT the ones of that fixture.

    python3 -I tool/gen_calculator_spec.py py-ballisticcalc test/data/calculator_spec.json

(`-I` ignores PYTHONPATH; the first argument is put on sys.path.  Needs a Python >= 3.11 with `typing_extensions`.)
"""

import json
import logging
import math
import sys
import warnings

sys.path.insert(0, sys.argv[1])

from py_ballisticcalc import (  # noqa: E402
    Ammo, Angular, Atmo, Distance, DragModel, Energy, Pressure, Shot, TableG1, TableG7, Temperature, Velocity, Weapon,
    Weight, Wind,
)
from py_ballisticcalc.engines import EulerIntegrationEngine, RK4IntegrationEngine, VelocityVerletIntegrationEngine  # noqa: E402

logging.getLogger("py_balcalc").setLevel(logging.ERROR)
warnings.simplefilter("ignore")

METHODS = ("rk4", "euler", "verlet", "rkck", "dopri", "tsitouras")  # BcIntegrationMethod order
FIXED = {"euler": EulerIntegrationEngine, "rk4": RK4IntegrationEngine, "verlet": VelocityVerletIntegrationEngine}
RANGE = 8

SHOTS = {
    "rifle65_wind_uphill": dict(
        drag="G7", bc=0.264, weight_gr=140, diameter_in=0.264, length_in=1.35, mv_mps=820,
        sight_in=1.5, twist_in=8, altitude_m=300, pressure_hpa=980, temperature_c=10, humidity_pct=40,
        winds=[dict(speed_mps=4, from_deg=90, until_m=None)], look_deg=5,
    ),
    "pistol_g1_icao": dict(
        drag="G1", bc=0.165, weight_gr=230, diameter_in=0.451, length_in=0.68, mv_mps=250,
        sight_in=1, twist_in=16, altitude_m=0, pressure_hpa=1013.25, temperature_c=15, humidity_pct=0,
        winds=[], look_deg=0,
    ),
}
RANGE_M, STEP_M, ZERO_M = 1200.0, 200.0, 300.0


def build(s):
    dm = DragModel(s["bc"], TableG7 if s["drag"] == "G7" else TableG1, weight=Weight.Grain(s["weight_gr"]),
                   diameter=Distance.Inch(s["diameter_in"]), length=Distance.Inch(s["length_in"]))
    atmo = Atmo(altitude=Distance.Meter(s["altitude_m"]), pressure=Pressure.hPa(s["pressure_hpa"]),
                temperature=Temperature.Celsius(s["temperature_c"]), humidity=s["humidity_pct"],
                powder_t=Temperature.Celsius(s["temperature_c"]))
    winds = [Wind(Velocity.MPS(w["speed_mps"]), Angular.Degree(w["from_deg"]),
                  None if w["until_m"] is None else Distance.Meter(w["until_m"])) for w in s["winds"]]
    return Shot(ammo=Ammo(dm, mv=Velocity.MPS(s["mv_mps"])), atmo=atmo,
                weapon=Weapon(sight_height=Distance.Inch(s["sight_in"]), twist=Distance.Inch(s["twist_in"])),
                winds=winds or None, look_angle=Angular.Degree(s["look_deg"]))


def engine(method):
    if method in FIXED:
        return FIXED[method]({})
    return RK4IntegrationEngine({"cStepMultiplier": 0.25})


def row(t):
    f = float
    return {
        "time": f(t.time), "distance": f(t.distance >> Distance.Foot), "height": f(t.height >> Distance.Foot),
        "slant_height": f(t.slant_height >> Distance.Foot), "drop_angle": f(t.drop_angle >> Angular.Radian),
        "windage": f(t.windage >> Distance.Foot), "slant_distance": f(t.slant_distance >> Distance.Foot),
        "angle": f(t.angle >> Angular.Radian), "velocity": f(t.velocity >> Velocity.FPS), "mach": f(t.mach),
        "energy": f(t.energy >> Energy.FootPound), "flag": int(t.flag),
    }


APEX_HOLD_DEG = 2.0  # find_apex needs a positive barrel elevation: the shot is fired with this hold


def one(item):
    sid, method = item
    spec = SHOTS[sid]
    e, shot = engine(method), build(SHOTS[sid])
    zero = e.zero_angle(shot, Distance.Meter(ZERO_M)) >> Angular.Radian
    rows = [row(t) for t in e.integrate(shot, Distance.Meter(RANGE_M), Distance.Meter(STEP_M), 0.0, RANGE).records]
    # a range that is not a multiple of the step, and a time step on top of the range step
    rows_short = [row(t) for t in e.integrate(shot, Distance.Meter(100), Distance.Meter(30), 0.0, RANGE).records]
    rows_timed = [row(t) for t in e.integrate(shot, Distance.Meter(300), Distance.Meter(100), 0.1, RANGE).records]
    shot.relative_angle = Angular.Degree(APEX_HOLD_DEG)
    apex = row(e.find_apex(shot))
    shot.relative_angle = Angular.Degree(0.0)
    dist, ang = e.find_max_range(shot, (0.0, 90.0))
    return {
        "shot": sid, "method": method, "zero_angle_rad": zero,
        "barrel_elevation_rad": zero - math.radians(spec["look_deg"]),
        "rows": rows, "rows_short": rows_short, "rows_timed": rows_timed, "apex": apex, "apex_hold_deg": APEX_HOLD_DEG,
        "max_range_ft": dist >> Distance.Foot, "max_range_angle_rad": ang >> Angular.Radian,
    }


if __name__ == "__main__":
    from multiprocessing import Pool

    with Pool() as pool:
        cases = pool.map(one, [(sid, m) for sid in SHOTS for m in METHODS])

    doc = {
        "meta": {"generator": "tool/gen_calculator_spec.py", "range_m": RANGE_M, "step_m": STEP_M, "zero_m": ZERO_M,
                 "oracle": "py_ballisticcalc pure-Python engines; adaptive methods: rk4 @ cStepMultiplier=0.25"},
        "shots": SHOTS, "cases": cases,
    }
    with open(sys.argv[2], "w") as fh:
        json.dump(doc, fh, indent=1)
        fh.write("\n")
    print(len(cases), "cases")
