"""py-ballisticcalc engines backed by dart-bclibc, one per integration method.

An adapter only: it describes py_ballisticcalc's `Shot` to `tool/py_bridge/bridge.dart` in plain numbers,
which rebuilds it as dart-bclibc's own `Shot`, runs it through the package (`toBcShot` -> `BcLibC` FFI ->
`toTrajectoryData`) and answers with the rows. So py-ballisticcalc's own test suite exercises the Dart
package instead of a Dart-side copy of it:

    uv run pytest py-ballisticcalc/tests --engine=dart_bclibc+rk4

Engines, registered as py-ballisticcalc entry points (see pyproject.toml), one per `BcIntegrationMethod`:
    dart_bclibc+rk4  dart_bclibc+euler  dart_bclibc+verlet  dart_bclibc+rkck  dart_bclibc+dopri
    dart_bclibc+tsitouras

    from py_ballisticcalc import Calculator
    calc = Calculator(engine="dart_bclibc+tsitouras")

Every operation is dart-bclibc's own (bclibc ABI v3): `integrate`, `integrate_raw_at`, `find_apex`, `find_max_range`, `zero_angle`
and `zero_point` (Newton, Ridder as the fallback), `find_zero_angle` and `find_zero_point` (Ridder, also the lofted arc). Only
when the library solved a zero by a fast path that has no trajectory point (a close target, a vertical shot) `zero_point`
falls back to py-ballisticcalc's own `BaseIntegrationEngine` code, which only needs `_integrate`. dense_output is supported: the
package returns the accepted steps of the integrator (`BcEngine.integrateDenseShot`), which become `HitResult.base_data`.
"""

# TrajectoryData._new_* build unit objects without unit conversion -- the fast path py-ballisticcalc's own
# engines take for every row; they are protected members of TrajectoryData.
# pyright: reportPrivateUsage=false

from __future__ import annotations

import math
from typing import Any

from py_ballisticcalc.engines.base_engine import (
    RAW_KEY_GETTERS,
    BaseEngineConfigDict,
    BaseIntegrationEngine,
    validate_angle_bracket,
)
from py_ballisticcalc.exceptions import (
    InterceptionError,
    OutOfRangeError,
    RangeError,
    SolverRuntimeError,
    ZeroFindingError,
)
from py_ballisticcalc.logger import logger
from py_ballisticcalc.shot import Shot, ShotProps
from py_ballisticcalc.trajectory_data import BaseTrajData, HitResult, TrajectoryData, TrajFlag
from py_ballisticcalc.unit import Angular, Distance, Pressure, Temperature, Velocity, Weight
from py_ballisticcalc.vector import Vector
from typing_extensions import override

from dart_bclibc._bridge import BridgeError, BridgeReplyError, bridge

__all__ = (
    "DartBclibcDormandPrinceEngine",
    "DartBclibcEulerEngine",
    "DartBclibcRK4Engine",
    "DartBclibcCashKarpEngine",
    "DartBclibcTsitourasEngine",
    "DartBclibcVerletEngine",
)

# BcTerminationReason (lib/ffi/bclibc_types.dart)
_TERM_NO_TERMINATE = 0
_TERM_TARGET_RANGE_REACHED = 1
_TERM_REASON_MAP = {
    2: RangeError.MinimumVelocityReached,
    3: RangeError.MaximumDropReached,
    4: RangeError.MinimumAltitudeReached,
}


def _pitch_for_elevation(props: ShotProps, look: float) -> float:
    """The pitch (zero elevation + relative angle) at which the barrel has the elevation the solvers set on `props`.

    The inverse of the exact canted-sight-plane composition of `Shot.barrel_elevation` (Python spec); Dart's
    `Shot.barrelElevation` is the same formula, so the shot the bridge rebuilds fires the elevation `props` has.
    """
    if props.cant_sine == 0.0:
        return props.barrel_elevation_rad - look
    from py_ballisticcalc.shot import _pitch_from_elevation  # noqa: PLC0415

    return _pitch_from_elevation(look, props.cant_cosine, props.cant_sine, props.barrel_elevation_rad, clamp=True)


def _num(value: float) -> float | None:
    """JSON has no NaN/inf; the bridge reads null as NaN (no Coriolis)."""
    return value if math.isfinite(value) else None


def _opt(value: float | None) -> float | None:
    return None if value is None else _num(value)


def _row_to_trajectory_data(r: list[Any]) -> TrajectoryData:
    def f(i: int) -> float:
        return math.nan if r[i] is None else r[i]

    return TrajectoryData(
        time=f(0),
        distance=TrajectoryData._new_feet(f(1)),
        velocity=TrajectoryData._new_fps(f(2)),
        mach=f(3),
        height=TrajectoryData._new_feet(f(4)),
        slant_height=TrajectoryData._new_feet(f(5)),
        drop_angle=TrajectoryData._new_rad(f(6)),
        windage=TrajectoryData._new_feet(f(7)),
        windage_angle=TrajectoryData._new_rad(f(8)),
        slant_distance=TrajectoryData._new_feet(f(9)),
        angle=TrajectoryData._new_rad(f(10)),
        density_ratio=f(11),
        drag=f(12),
        energy=TrajectoryData._new_ft_lb(f(13)),
        ogw=TrajectoryData._new_lb(f(14)),
        flag=int(r[15]),
    )


def _step_to_base_traj_data(r: list[Any]) -> BaseTrajData:
    """One accepted step of the integrator: time, position x y z, velocity x y z, mach (BaseTrajData in bridge.dart)."""
    return BaseTrajData(time=r[0], position=Vector(r[1], r[2], r[3]), velocity=Vector(r[4], r[5], r[6]), mach=r[7])


def _raise_solver_error(error: dict[str, Any], note: str) -> None:
    """Turn a bridge error object into the exception py-ballisticcalc's own engines raise."""
    kind = error["kind"]
    message = error.get("message", "")
    if kind == "out_of_range":
        raise OutOfRangeError(
            Distance.Feet(error["requested_distance_ft"]),
            Distance.Feet(error["max_range_ft"]) if error.get("max_range_ft") is not None else None,
            Angular.Radian(error["look_angle_rad"]) if error.get("look_angle_rad") is not None else None,
        )
    if kind == "interception":
        last = error.get("interception")
        if last is None:  # the library gave no last point (it always does for this status)
            raise SolverRuntimeError(f"{note}: {message}")
        raise InterceptionError(message, (_step_to_base_traj_data(last["raw"]), _row_to_trajectory_data(last["point"])))
    if kind == "zero_finding":
        raise ZeroFindingError(
            error["zero_finding_error"],
            error["iterations_count"],
            Angular.Radian(error["last_barrel_elevation_rad"]),
        )
    # the kinds that are not a solver's (bclibc 2.2), as the Cython layer raises them: a domain or argument error is a
    # ValueError, an index or a value outside the data an IndexError, the rest a RuntimeError
    if kind in ("domain", "invalid_argument"):
        raise ValueError(message)
    if kind == "out_of_bounds":
        raise IndexError(message)
    if kind == "runtime":
        raise RuntimeError(message)
    if kind == "solver":
        raise SolverRuntimeError(f"{note}: {message}")
    if error.get("type") == "ArgumentError":
        raise ValueError(message)
    raise BridgeError(f"{note}: dart {error.get('type')}: {message}")


class DartBclibcIntegrationEngineBase(BaseIntegrationEngine):
    """Shared implementation; subclasses pick the integration method."""

    METHOD: str  # BcIntegrationMethod name understood by bridge.dart

    def __init__(self, config: BaseEngineConfigDict | None) -> None:
        super().__init__(config)
        self.integration_step_count: int = 0
        self.trajectory_count = 0
        bridge().request("info")  # starts the Dart process now, so a missing SDK fails at construction

    # region Request building
    def _config_dict(self) -> dict[str, Any]:
        cfg = self._config
        return {
            **self._tolerances_dict(),
            "step_multiplier": cfg.cStepMultiplier,
            "zero_finding_accuracy": cfg.cZeroFindingAccuracy,
            "minimum_velocity": cfg.cMinimumVelocity,
            "maximum_drop": cfg.cMaximumDrop,
            "max_iterations": cfg.cMaxIterations,
            "gravity_constant": cfg.cGravityConstant,
            "minimum_altitude": cfg.cMinimumAltitude,
        }

    def _tolerances_dict(self) -> dict[str, Any]:
        """The tolerances of an adaptive engine (none for a fixed-step one)."""
        return {}

    @staticmethod
    def _shot_dict(props: ShotProps) -> dict[str, Any]:
        """Describe props.shot for bridge.dart.

        Engines (the zero/apex/max-range code in BaseIntegrationEngine) steer by setting
        `props.barrel_elevation_rad` rather than the Shot, so when the two differ the Shot's relative angle
        is solved from the elevation (exact inverse of `Shot.barrel_elevation`, as Dart's `Shot.barrelElevation`).
        """
        shot: Shot = props.shot
        ammo, atmo, weapon = shot.ammo, shot.atmo, shot.weapon
        look = shot.look_angle >> Angular.Radian
        zero_elevation = weapon.zero_elevation >> Angular.Radian
        relative = shot.relative_angle >> Angular.Radian
        if props.barrel_elevation_rad != shot.barrel_elevation >> Angular.Radian:
            relative = _pitch_for_elevation(props, look) - zero_elevation
        dm = ammo.dm
        return {
            "ammo": {
                "dm": {
                    "bc": props.bc,
                    "drag_table": [[dp.Mach, dp.CD] for dp in dm.drag_table],
                    "weight_grain": dm.weight >> Weight.Grain,
                    "diameter_inch": dm.diameter >> Distance.Inch,
                    "length_inch": dm.length >> Distance.Inch,
                },
                "mv_fps": ammo.mv >> Velocity.FPS,
                "powder_temp_c": ammo.powder_temp >> Temperature.Celsius,
                "temp_modifier": ammo.temp_modifier,
                "use_powder_sensitivity": bool(ammo.use_powder_sensitivity),
            },
            "atmo": {
                "altitude_ft": atmo.altitude >> Distance.Foot,
                "pressure_hpa": atmo.pressure >> Pressure.hPa,
                "temperature_c": atmo.temperature >> Temperature.Celsius,
                "humidity": atmo.humidity,
                "powder_temp_c": atmo.powder_temp >> Temperature.Celsius,
            },
            "weapon": {
                "sight_height_ft": weapon.sight_height >> Distance.Foot,
                "twist_inch": weapon.twist >> Distance.Inch,
                "zero_elevation_rad": zero_elevation,
            },
            "look_angle_rad": look,
            "relative_angle_rad": relative,
            "cant_angle_rad": shot.cant_angle >> Angular.Radian,
            "winds": [
                {
                    "velocity_fps": w.velocity >> Velocity.FPS,
                    "direction_from_rad": w.direction_from >> Angular.Radian,
                    "until_distance_ft": w.until_distance >> Distance.Foot,
                }
                for w in props.winds
            ],
            "azimuth_deg": _opt(shot.azimuth),
            "latitude_deg": _opt(shot.latitude),
        }

    def _call(self, op: str, props: ShotProps, note: str, **payload: Any) -> dict[str, Any]:
        try:
            return bridge().request(
                op, method=self.METHOD, config=self._config_dict(), shot=self._shot_dict(props), **payload
            )
        except BridgeReplyError as exc:
            _raise_solver_error(exc.error, note)
            raise  # unreachable; _raise_solver_error always raises

    # endregion

    def _after_integrate(self, stats: dict[str, int] | None) -> None:
        """Called with the step statistics of the integration the library just made (None for a fixed-step method)."""

    # region Operations (all native)
    def _shot_call(self, op: str, shot_info: Shot, note: str, **payload: Any) -> dict[str, Any]:
        return self._call(op, self._init_trajectory(shot_info), note, **payload)

    @staticmethod
    def _feet(distance: Distance) -> float | None:
        return _num(distance >> Distance.Foot)

    def _zero(self, op: str, shot_info: Shot, distance: Distance, **payload: Any) -> dict[str, Any]:
        return self._shot_call(op, shot_info, f"dart-bclibc {op} failed", distance_ft=self._feet(distance), **payload)

    @override
    def zero_angle(self, shot_info: Shot, distance: Distance) -> Angular:
        """Newton's method with Ridder's as the fallback (the library's `zero_angle_with_fallback`)."""
        return Angular.Radian(self._zero("zero_angle", shot_info, distance)["angle_rad"])

    @override
    def zero_point(self, shot_info: Shot, distance: Distance) -> tuple[Angular, TrajectoryData]:
        try:
            res = self._zero("zero_point", shot_info, distance)
        except SolverRuntimeError:
            # a fast path of the library has an angle but no point: py-ballisticcalc's own code finds one
            return super().zero_point(shot_info, distance)
        return Angular.Radian(res["angle_rad"]), _row_to_trajectory_data(res["point"])

    @override
    def find_zero_angle(self, shot_info: Shot, distance: Distance, lofted: bool = False) -> Angular:
        return Angular.Radian(self._zero("find_zero_angle", shot_info, distance, lofted=lofted)["angle_rad"])

    @override
    def find_zero_point(
        self, shot_info: Shot, distance: Distance, lofted: bool = False
    ) -> tuple[Angular, TrajectoryData]:
        res = self._zero("find_zero_point", shot_info, distance, lofted=lofted)
        return Angular.Radian(res["angle_rad"]), _row_to_trajectory_data(res["point"])

    @override
    def find_apex(self, shot_info: Shot) -> TrajectoryData:
        return _row_to_trajectory_data(self._shot_call("apex", shot_info, "dart-bclibc find apex failed")["point"])

    @override
    def find_max_range(
        self, shot_info: Shot, angle_bracket_deg: tuple[float, float] = (0, 90)
    ) -> tuple[Distance, Angular]:
        validate_angle_bracket(angle_bracket_deg)  # a non-finite bound is a SolverRuntimeError, as in every engine
        res = self._shot_call(
            "max_range",
            shot_info,
            "dart-bclibc find max range failed",
            low_deg=_num(float(angle_bracket_deg[0])),
            high_deg=_num(float(angle_bracket_deg[1])),
        )
        return Distance.Foot(res["max_range_ft"]), Angular.Radian(res["angle_rad"])

    @override
    def integrate_raw_at(
        self, shot_info: Shot, key_attribute: str, target_value: float
    ) -> tuple[BaseTrajData, TrajectoryData]:
        if key_attribute not in RAW_KEY_GETTERS:  # as the Cython engines: an unknown key is an AttributeError
            raise AttributeError(f"unknown key attribute {key_attribute!r} (one of {', '.join(RAW_KEY_GETTERS)})")
        res = self._shot_call(
            "raw_at",
            shot_info,
            "dart-bclibc integrate_raw_at failed",
            key=key_attribute,
            value=_num(target_value),
        )
        return _step_to_base_traj_data(res["raw"]), _row_to_trajectory_data(res["point"])

    # endregion

    @override
    def _integrate(
        self,
        props: ShotProps,
        range_limit_ft: float,
        range_step_ft: float,
        time_step: float = 0.0,
        filter_flags: TrajFlag | int = TrajFlag.NONE,
        dense_output: bool = False,
        **kwargs: Any,
    ) -> HitResult:
        self.trajectory_count += 1
        props.filter_flags = filter_flags
        payload: dict[str, Any] = {}
        if dense_output:
            # the accepted steps of the integrator (the adaptive methods run at the tolerances of the engine)
            payload["dense"] = True
            props.calc_step = self.get_calc_step()
        res = self._call(
            "integrate",
            props,
            "dart-bclibc integrate failed",
            range_ft=_num(range_limit_ft),
            step_ft=_num(range_step_ft),
            time_step=time_step,
            flags=int(filter_flags),
            **payload,
        )
        self._after_integrate(res.get("stats"))
        records = [_row_to_trajectory_data(r) for r in res["rows"]]
        base_data = (
            [_step_to_base_traj_data(r) for r in res["dense_steps"]] if dense_output else None
        )
        logger.debug(f"dart-bclibc ({self.METHOD}) emitted {len(records)} rows")
        self.integration_step_count += len(records)
        reason = _TERM_REASON_MAP.get(res["reason"])
        error = RangeError(reason, records) if reason is not None else None
        return HitResult(props, records, base_data, filter_flags > 0, error)


class DartBclibcAdaptiveEngineBase(DartBclibcIntegrationEngineBase):
    """An adaptive engine (Cash-Karp, Dormand-Prince, Tsitouras) with SciPy-style tolerances.

    `relative_tolerance` and a scalar `absolute_tolerance` (both default to 1e-6) can be given in the config dict, or set
    as attributes; they apply to every operation, as in the library (`BcConfig.relativeTolerance`).
    """

    def __init__(self, config: BaseEngineConfigDict | None) -> None:
        rtol = atol = 1e-6
        base_config: Any = config
        if isinstance(config, dict):
            base_config = dict(config)
            rtol = base_config.pop("relative_tolerance", rtol)
            atol = base_config.pop("absolute_tolerance", atol)
        super().__init__(base_config)
        self._relative_tolerance = 1e-6
        self._absolute_tolerance = 1e-6
        self._last_accepted = self._last_rejected = 0
        self.relative_tolerance = rtol
        self.absolute_tolerance = atol

    @property
    def relative_tolerance(self) -> float:
        """SciPy-style relative local-error tolerance (default 1e-6)."""
        return self._relative_tolerance

    @relative_tolerance.setter
    def relative_tolerance(self, value: float) -> None:
        value = float(value)
        if not math.isfinite(value) or value <= 0.0:
            raise ValueError("relative_tolerance must be finite and positive")
        self._relative_tolerance = value

    @property
    def absolute_tolerance(self) -> float:
        """Scalar SciPy-style absolute local-error tolerance (default 1e-6)."""
        return self._absolute_tolerance

    @absolute_tolerance.setter
    def absolute_tolerance(self, value: float) -> None:
        value = float(value)
        if not math.isfinite(value) or value < 0.0:
            raise ValueError("absolute_tolerance must be finite and non-negative")
        self._absolute_tolerance = value

    @override
    def _tolerances_dict(self) -> dict[str, Any]:
        return {"relative_tolerance": self._relative_tolerance, "absolute_tolerance": self._absolute_tolerance}

    @override
    def _after_integrate(self, stats: dict[str, int] | None) -> None:
        if stats is not None:
            self._last_accepted, self._last_rejected = stats["accepted"], stats["rejected"]

    def get_step_stats(self) -> tuple[int, int]:
        """(accepted, rejected) step counts of this instance's most recent `integrate()` call."""
        return self._last_accepted, self._last_rejected


class DartBclibcRK4Engine(DartBclibcIntegrationEngineBase):
    """dart-bclibc, classic fixed-step RK4."""

    METHOD = "rk4"


class DartBclibcEulerEngine(DartBclibcIntegrationEngineBase):
    """dart-bclibc, fixed-step Euler."""

    METHOD = "euler"


class DartBclibcVerletEngine(DartBclibcIntegrationEngineBase):
    """dart-bclibc, velocity Verlet."""

    METHOD = "verlet"


# The class names carry the family names ("CashKarp", "DormandPrince", ...) that py-ballisticcalc's tests key their tolerances on.
class DartBclibcCashKarpEngine(DartBclibcAdaptiveEngineBase):
    """dart-bclibc, adaptive Cash-Karp RKCK."""

    METHOD = "rkck"


class DartBclibcDormandPrinceEngine(DartBclibcAdaptiveEngineBase):
    """dart-bclibc, adaptive Dormand-Prince."""

    METHOD = "dopri"


class DartBclibcTsitourasEngine(DartBclibcAdaptiveEngineBase):
    """dart-bclibc, adaptive Tsitouras 5(4)."""

    METHOD = "tsitouras"
