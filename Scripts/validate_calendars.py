#!/usr/bin/env python3
"""Strict validator for MarketWrist exchange calendar JSON files.

Validates schemaVersion, required fields, IANA timezone via zoneinfo.ZoneInfo,
session monotonicity/non-overlap/<=24h daily span, override consistency,
SHA-256 integrity, and byte-for-byte directory sync between:
- Resources/Calendars/
- Packages/MarketCore/Sources/MarketCore/Resources/Calendars/

Uses only the Python standard library. Returns non-zero exit code on failure.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import re
import sys
import zoneinfo
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
PRIMARY_CALENDAR_DIR = REPO_ROOT / "Resources" / "Calendars"
PACKAGE_CALENDAR_DIR = (
    REPO_ROOT
    / "Packages"
    / "MarketCore"
    / "Sources"
    / "MarketCore"
    / "Resources"
    / "Calendars"
)

EXPECTED_MARKETS = ("XSHG", "XHKG", "XNAS", "XTKS", "XKRX")
ALLOWED_CURRENCIES = {"CNY", "HKD", "USD", "JPY", "KRW"}
ALLOWED_SESSION_TYPES = {
    "PRE_MARKET",
    "OPENING_AUCTION",
    "REGULAR_AM",
    "LUNCH_BREAK",
    "REGULAR_PM",
    "REGULAR",
    "CLOSING_AUCTION",
    "AFTER_HOURS",
}
ALLOWED_OVERRIDE_KINDS = {
    "CLOSED_HOLIDAY",
    "EARLY_CLOSE",
    "DELAYED_OPEN",
    "ADJUSTED_WEEKEND_CLOSED",
}
REQUIRED_TOP_LEVEL_KEYS = {
    "schemaVersion",
    "marketId",
    "displayNameZh",
    "displayNameEn",
    "shortCode",
    "timezone",
    "currency",
    "calendarVersion",
    "coverageStart",
    "coverageEnd",
    "verifiedUntil",
    "source",
    "notes",
    "defaultWeekdays",
    "defaultSessions",
    "dailyOverrides",
    "defaultIndices",
    "sha256",
}
REQUIRED_SESSION_KEYS = {"type", "startLocal", "endLocal", "crossesMidnight"}
OPTIONAL_SESSION_KEYS = {"randomCloseEarliestLocal", "randomCloseLatestLocal"}
ALLOWED_SESSION_KEYS = REQUIRED_SESSION_KEYS | OPTIONAL_SESSION_KEYS
REQUIRED_OVERRIDE_KEYS = {
    "date",
    "kind",
    "reasonZh",
    "reasonEn",
    "provisional",
    "sessions",
}

DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
TIME_RE = re.compile(r"^(?:[01]\d|2[0-3]):[0-5]\d$")
INDEX_RE = re.compile(r"^[A-Z0-9]+:INDEX:[A-Z0-9._-]+$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
IANA_FORMAT_RE = re.compile(r"^[A-Z][A-Za-z0-9_+-]+(?:/[A-Za-z0-9_+-]+)+$")

# Used ONLY when the Python runtime has zero tzdata (zoneinfo.available_timezones() is empty,
# e.g. Windows without the optional tzdata package or PYTHONTZPATH).
FALLBACK_IANA_TIMEZONES = {
    "Africa/Johannesburg",
    "America/Chicago",
    "America/Denver",
    "America/Los_Angeles",
    "America/New_York",
    "America/Sao_Paulo",
    "America/Toronto",
    "Asia/Bangkok",
    "Asia/Dubai",
    "Asia/Hong_Kong",
    "Asia/Jakarta",
    "Asia/Kolkata",
    "Asia/Kuala_Lumpur",
    "Asia/Manila",
    "Asia/Riyadh",
    "Asia/Seoul",
    "Asia/Shanghai",
    "Asia/Singapore",
    "Asia/Taipei",
    "Asia/Tokyo",
    "Australia/Melbourne",
    "Australia/Sydney",
    "Europe/Amsterdam",
    "Europe/Berlin",
    "Europe/Frankfurt",
    "Europe/London",
    "Europe/Madrid",
    "Europe/Milan",
    "Europe/Paris",
    "Europe/Zurich",
    "Pacific/Auckland",
}


def compute_canonical_sha256(payload: dict[str, Any]) -> str:
    """Compute SHA-256 digest of canonical JSON without the 'sha256' key."""
    payload_without_sha = {k: v for k, v in payload.items() if k != "sha256"}
    canonical = json.dumps(
        payload_without_sha,
        sort_keys=True,
        ensure_ascii=False,
        separators=(",", ":"),
    ).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()


def _is_strict_int(value: Any) -> bool:
    return isinstance(value, int) and not isinstance(value, bool)


def _is_nonempty_str(value: Any) -> bool:
    return isinstance(value, str) and len(value.strip()) > 0


def _parse_iso_date(value: Any, label: str, errors: list[str]) -> dt.date | None:
    if not isinstance(value, str) or not DATE_RE.match(value):
        errors.append(f"{label} must be YYYY-MM-DD string, got {value!r}")
        return None
    try:
        return dt.date.fromisoformat(value)
    except ValueError as exc:
        errors.append(f"{label} is not a valid calendar date ({value!r}): {exc}")
        return None


def _parse_hhmm_minutes(value: Any, label: str, errors: list[str]) -> int | None:
    if not isinstance(value, str) or not TIME_RE.match(value):
        errors.append(f"{label} must be HH:mm (00:00..23:59), got {value!r}")
        return None
    hour_str, minute_str = value.split(":")
    return int(hour_str) * 60 + int(minute_str)


def validate_timezone(
    tz_name: Any,
    errors: list[str],
    *,
    require_tzdata: bool = False,
    warnings: list[str] | None = None,
) -> None:
    """Validate IANA timezone using zoneinfo.ZoneInfo (with empty-tzdb guard on Windows)."""
    if not _is_nonempty_str(tz_name) or not IANA_FORMAT_RE.match(tz_name):
        errors.append(f"timezone must be a valid IANA Area/Location string, got {tz_name!r}")
        return

    try:
        zoneinfo.ZoneInfo(tz_name)
        return
    except zoneinfo.ZoneInfoNotFoundError as exc:
        available = zoneinfo.available_timezones()
        if available:
            errors.append(f"timezone {tz_name!r} is not a recognized IANA timezone: {exc}")
            return
        if require_tzdata:
            errors.append(
                f"timezone {tz_name!r} could not be verified because host Python has no tzdata: {exc}"
            )
            return
        if tz_name not in FALLBACK_IANA_TIMEZONES:
            errors.append(
                f"timezone {tz_name!r} is not a recognized canonical IANA timezone"
            )
            return
        if warnings is not None:
            warnings.append(
                "host Python has empty zoneinfo tzdata; validated IANA timezone via canonical fallback table"
            )


def validate_sessions(
    sessions: Any,
    label: str,
    errors: list[str],
    *,
    allow_empty: bool = False,
) -> None:
    """Validate a list of SessionTemplate objects for schema, monotonicity, non-overlap, and <=24h span."""
    if not isinstance(sessions, list):
        errors.append(f"{label} must be a list")
        return
    if not allow_empty and len(sessions) == 0:
        errors.append(f"{label} must not be empty")
        return
    if len(sessions) == 0:
        return

    intervals: list[tuple[int, int, str]] = []
    for idx, session in enumerate(sessions):
        item_label = f"{label}[{idx}]"
        if not isinstance(session, dict):
            errors.append(f"{item_label} must be an object")
            continue

        keys = set(session.keys())
        missing = REQUIRED_SESSION_KEYS - keys
        extra = keys - ALLOWED_SESSION_KEYS
        if missing:
            errors.append(f"{item_label} missing keys: {sorted(missing)}")
        if extra:
            errors.append(f"{item_label} has unexpected keys: {sorted(extra)}")

        session_type = session.get("type")
        if session_type not in ALLOWED_SESSION_TYPES:
            errors.append(f"{item_label}.type invalid: {session_type!r}")

        crosses = session.get("crossesMidnight")
        if not isinstance(crosses, bool):
            errors.append(f"{item_label}.crossesMidnight must be bool, got {crosses!r}")
            continue

        start_min = _parse_hhmm_minutes(session.get("startLocal"), f"{item_label}.startLocal", errors)
        end_min = _parse_hhmm_minutes(session.get("endLocal"), f"{item_label}.endLocal", errors)
        if start_min is None or end_min is None:
            continue

        if not crosses:
            if end_min <= start_min:
                errors.append(
                    f"{item_label} has endLocal ({session.get('endLocal')}) <= startLocal ({session.get('startLocal')}) while crossesMidnight=false"
                )
                continue
            effective_end = end_min
        else:
            if end_min >= start_min:
                errors.append(
                    f"{item_label} has crossesMidnight=true but endLocal ({session.get('endLocal')}) >= startLocal ({session.get('startLocal')})"
                )
                continue
            effective_end = end_min + 24 * 60

        duration = effective_end - start_min
        if duration <= 0 or duration > 24 * 60:
            errors.append(f"{item_label} duration {duration}m is out of (0, 1440]")
            continue

        earliest_key = "randomCloseEarliestLocal"
        latest_key = "randomCloseLatestLocal"
        has_earliest = earliest_key in session
        has_latest = latest_key in session
        if has_earliest != has_latest:
            errors.append(
                f"{item_label} must specify both {earliest_key} and {latest_key} together"
            )
        elif has_earliest and has_latest:
            if session_type != "CLOSING_AUCTION":
                errors.append(
                    f"{item_label} randomClose window is only permitted on CLOSING_AUCTION, got {session_type!r}"
                )
            e_min = _parse_hhmm_minutes(session[earliest_key], f"{item_label}.{earliest_key}", errors)
            l_min = _parse_hhmm_minutes(session[latest_key], f"{item_label}.{latest_key}", errors)
            if e_min is not None and l_min is not None:
                if crosses:
                    e_eff = e_min + 24 * 60 if e_min < start_min else e_min
                    l_eff = l_min + 24 * 60 if l_min < start_min else l_min
                else:
                    e_eff = e_min
                    l_eff = l_min
                if not (start_min <= e_eff <= l_eff <= effective_end):
                    errors.append(
                        f"{item_label} random close window [{session[earliest_key]}, {session[latest_key]}] outside session [{session['startLocal']}, {session['endLocal']}]"
                    )

        intervals.append((start_min, effective_end, str(session_type)))

    for idx in range(1, len(intervals)):
        prev_start, prev_end, prev_type = intervals[idx - 1]
        cur_start, cur_end, cur_type = intervals[idx]
        if cur_start < prev_end:
            errors.append(
                f"{label} intervals overlap or are out of order: "
                f"[{idx - 1}:{prev_type} {prev_start}-{prev_end}) vs [{idx}:{cur_type} {cur_start}-{cur_end})"
            )

    if intervals:
        total_span = max(end for _, end, _ in intervals) - min(start for start, _, _ in intervals)
        if total_span <= 0 or total_span > 24 * 60:
            errors.append(
                f"{label} total daily span {total_span}m exceeds 24h (1440m)"
            )


def validate_calendar_data(
    data: Any,
    *,
    expected_market_id: str | None = None,
    require_tzdata: bool = False,
) -> tuple[list[str], list[str]]:
    """Validate one parsed calendar JSON payload. Returns (errors, warnings)."""
    errors: list[str] = []
    warnings: list[str] = []

    if not isinstance(data, dict):
        return ["Top-level JSON value must be an object"], warnings

    keys = set(data.keys())
    missing = REQUIRED_TOP_LEVEL_KEYS - keys
    extra = keys - REQUIRED_TOP_LEVEL_KEYS
    if missing:
        errors.append(f"Missing top-level keys: {sorted(missing)}")
    if extra:
        errors.append(f"Unexpected top-level keys: {sorted(extra)}")

    schema_version = data.get("schemaVersion")
    if not _is_strict_int(schema_version) or schema_version != 1:
        errors.append(f"schemaVersion must be integer 1, got {schema_version!r}")

    market_id = data.get("marketId")
    if market_id not in EXPECTED_MARKETS:
        errors.append(f"marketId must be one of {EXPECTED_MARKETS}, got {market_id!r}")
    elif expected_market_id is not None and market_id != expected_market_id:
        errors.append(f"marketId {market_id!r} does not match expected {expected_market_id!r}")

    for field in ("displayNameZh", "displayNameEn", "shortCode", "calendarVersion", "source", "notes"):
        if not _is_nonempty_str(data.get(field)):
            errors.append(f"{field} must be a non-empty string")

    currency = data.get("currency")
    if currency not in ALLOWED_CURRENCIES:
        errors.append(f"currency must be one of {sorted(ALLOWED_CURRENCIES)}, got {currency!r}")

    validate_timezone(
        data.get("timezone"),
        errors,
        require_tzdata=require_tzdata,
        warnings=warnings,
    )

    cov_start = _parse_iso_date(data.get("coverageStart"), "coverageStart", errors)
    cov_end = _parse_iso_date(data.get("coverageEnd"), "coverageEnd", errors)
    verified_until = _parse_iso_date(data.get("verifiedUntil"), "verifiedUntil", errors)
    if cov_start and cov_end and cov_end < cov_start:
        errors.append(f"coverageEnd ({cov_end}) < coverageStart ({cov_start})")
    if cov_start and cov_end and verified_until:
        if not (cov_start <= verified_until <= cov_end):
            errors.append(
                f"verifiedUntil ({verified_until}) must be within [{cov_start}, {cov_end}]"
            )

    weekdays = data.get("defaultWeekdays")
    if not isinstance(weekdays, list) or len(weekdays) == 0:
        errors.append("defaultWeekdays must be a non-empty list")
    else:
        if not all(_is_strict_int(w) and 1 <= w <= 7 for w in weekdays):
            errors.append(f"defaultWeekdays must contain integers 1..7, got {weekdays!r}")
        elif weekdays != sorted(set(weekdays)):
            errors.append(f"defaultWeekdays must be strictly ascending without duplicates, got {weekdays!r}")

    validate_sessions(data.get("defaultSessions"), "defaultSessions", errors, allow_empty=False)

    indices = data.get("defaultIndices")
    if not isinstance(indices, list) or len(indices) == 0:
        errors.append("defaultIndices must be a non-empty list")
    else:
        for idx, item in enumerate(indices):
            if not isinstance(item, str) or not INDEX_RE.match(item):
                errors.append(f"defaultIndices[{idx}] invalid format (expected MIC:INDEX:SYMBOL): {item!r}")

    overrides = data.get("dailyOverrides")
    if not isinstance(overrides, list):
        errors.append("dailyOverrides must be a list")
    else:
        prev_date: dt.date | None = None
        for idx, entry in enumerate(overrides):
            o_label = f"dailyOverrides[{idx}]"
            if not isinstance(entry, dict):
                errors.append(f"{o_label} must be an object")
                continue

            o_keys = set(entry.keys())
            o_missing = REQUIRED_OVERRIDE_KEYS - o_keys
            o_extra = o_keys - REQUIRED_OVERRIDE_KEYS
            if o_missing:
                errors.append(f"{o_label} missing keys: {sorted(o_missing)}")
            if o_extra:
                errors.append(f"{o_label} unexpected keys: {sorted(o_extra)}")

            o_date = _parse_iso_date(entry.get("date"), f"{o_label}.date", errors)
            if o_date is not None:
                if cov_start and o_date < cov_start:
                    errors.append(f"{o_label}.date ({o_date}) < coverageStart ({cov_start})")
                if cov_end and o_date > cov_end:
                    errors.append(f"{o_label}.date ({o_date}) > coverageEnd ({cov_end})")
                if prev_date is not None:
                    if o_date == prev_date:
                        errors.append(f"Duplicate dailyOverride date: {o_date}")
                    elif o_date < prev_date:
                        errors.append(
                            f"dailyOverrides not sorted ascending: {prev_date} followed by {o_date}"
                        )
                prev_date = o_date

            kind = entry.get("kind")
            if kind not in ALLOWED_OVERRIDE_KINDS:
                errors.append(f"{o_label}.kind invalid: {kind!r}")

            if not _is_nonempty_str(entry.get("reasonZh")):
                errors.append(f"{o_label}.reasonZh must be a non-empty string")
            if not _is_nonempty_str(entry.get("reasonEn")):
                errors.append(f"{o_label}.reasonEn must be a non-empty string")
            if not isinstance(entry.get("provisional"), bool):
                errors.append(f"{o_label}.provisional must be bool")

            o_sessions = entry.get("sessions")
            if kind in ("CLOSED_HOLIDAY", "ADJUSTED_WEEKEND_CLOSED"):
                if o_sessions != []:
                    errors.append(f"{o_label}.sessions must be [] for {kind}")
                if kind == "ADJUSTED_WEEKEND_CLOSED" and o_date is not None:
                    if o_date.isoweekday() not in (6, 7):
                        errors.append(
                            f"{o_label} has kind=ADJUSTED_WEEKEND_CLOSED on non-weekend {o_date}"
                        )
            elif kind in ("EARLY_CLOSE", "DELAYED_OPEN"):
                validate_sessions(o_sessions, f"{o_label}.sessions", errors, allow_empty=False)

    sha_val = data.get("sha256")
    if not isinstance(sha_val, str) or not SHA256_RE.match(sha_val):
        errors.append(f"sha256 must be 64-char lowercase hex string, got {sha_val!r}")
    else:
        expected_sha = compute_canonical_sha256(data)
        if sha_val != expected_sha:
            errors.append(f"sha256 mismatch: file={sha_val}, computed={expected_sha}")

    return errors, warnings


def validate_calendar_file(
    file_path: Path,
    *,
    expected_market_id: str | None = None,
    require_tzdata: bool = False,
) -> tuple[list[str], list[str]]:
    """Load and validate a single calendar JSON file."""
    if not file_path.is_file():
        return [f"Missing file: {file_path}"], []
    try:
        raw_text = file_path.read_text(encoding="utf-8")
        data = json.loads(raw_text)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return [f"Failed to read/parse JSON {file_path}: {exc}"], []
    return validate_calendar_data(
        data,
        expected_market_id=expected_market_id,
        require_tzdata=require_tzdata,
    )


def validate_directories(
    primary_dir: Path = PRIMARY_CALENDAR_DIR,
    package_dir: Path = PACKAGE_CALENDAR_DIR,
    *,
    require_tzdata: bool = False,
) -> tuple[list[str], list[str]]:
    """Validate all 5 exchange calendars and byte-for-byte sync across both directories."""
    errors: list[str] = []
    warnings: list[str] = []

    for label, directory in (("primary", primary_dir), ("package", package_dir)):
        if not directory.is_dir():
            errors.append(f"Missing {label} calendar directory: {directory}")
            return errors, warnings

    expected_filenames = {f"{m}.json" for m in EXPECTED_MARKETS}
    primary_files = {p.name for p in primary_dir.glob("*.json")}
    package_files = {p.name for p in package_dir.glob("*.json")}
    if primary_files != expected_filenames:
        errors.append(
            f"Primary directory files mismatch: expected={sorted(expected_filenames)}, actual={sorted(primary_files)}"
        )
    if package_files != expected_filenames:
        errors.append(
            f"Package directory files mismatch: expected={sorted(expected_filenames)}, actual={sorted(package_files)}"
        )

    for market_id in EXPECTED_MARKETS:
        primary_path = primary_dir / f"{market_id}.json"
        package_path = package_dir / f"{market_id}.json"

        file_errors, file_warnings = validate_calendar_file(
            primary_path,
            expected_market_id=market_id,
            require_tzdata=require_tzdata,
        )
        errors.extend(f"[{market_id}] {e}" for e in file_errors)
        warnings.extend(file_warnings)

        if not package_path.is_file():
            errors.append(f"[{market_id}] Missing synced file in package dir: {package_path}")
            continue

        if primary_path.is_file():
            primary_bytes = primary_path.read_bytes()
            package_bytes = package_path.read_bytes()
            if primary_bytes != package_bytes:
                errors.append(
                    f"[{market_id}] Byte mismatch between {primary_path} ({len(primary_bytes)}B) "
                    f"and {package_path} ({len(package_bytes)}B)"
                )

    return errors, sorted(set(warnings))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate MarketWrist exchange calendar JSON files."
    )
    parser.add_argument(
        "--primary-dir",
        type=Path,
        default=PRIMARY_CALENDAR_DIR,
        help="Primary calendar JSON directory (default: Resources/Calendars).",
    )
    parser.add_argument(
        "--package-dir",
        type=Path,
        default=PACKAGE_CALENDAR_DIR,
        help="Synced MarketCore package calendar directory.",
    )
    parser.add_argument(
        "--require-tzdata",
        action="store_true",
        help="Fail if Python zoneinfo has no tzdata installed.",
    )
    args = parser.parse_args(argv)

    errors, warnings = validate_directories(
        primary_dir=args.primary_dir,
        package_dir=args.package_dir,
        require_tzdata=args.require_tzdata,
    )
    for w in warnings:
        print(f"WARNING: {w}", file=sys.stderr)

    if errors:
        print(f"Calendar validation FAILED with {len(errors)} error(s):", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(
        f"Calendar validation PASSED: {len(EXPECTED_MARKETS)} markets verified and byte-synced "
        f"({args.primary_dir} == {args.package_dir})."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
