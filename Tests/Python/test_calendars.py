"""Comprehensive unit tests for MarketWrist exchange calendars, generator, and validator."""

from __future__ import annotations

import copy
import datetime as dt
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock
import zoneinfo

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPTS_DIR = REPO_ROOT / "Scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import generate_calendars as gen  # noqa: E402
import validate_calendars as val  # noqa: E402


def _load_market(market_id: str) -> dict:
    path = val.PRIMARY_CALENDAR_DIR / f"{market_id}.json"
    return json.loads(path.read_text(encoding="utf-8"))


def _overrides_by_date(calendar_data: dict) -> dict[str, dict]:
    return {entry["date"]: entry for entry in calendar_data["dailyOverrides"]}


class CalendarGenerationAndSyncTests(unittest.TestCase):
    def test_all_five_markets_exist_and_are_byte_identical_across_directories(self) -> None:
        errors, _ = val.validate_directories()
        self.assertEqual(errors, [])

        for market_id in val.EXPECTED_MARKETS:
            primary = val.PRIMARY_CALENDAR_DIR / f"{market_id}.json"
            package = val.PACKAGE_CALENDAR_DIR / f"{market_id}.json"
            self.assertTrue(primary.is_file(), f"Missing {primary}")
            self.assertTrue(package.is_file(), f"Missing {package}")
            self.assertEqual(primary.read_bytes(), package.read_bytes())

    def test_generator_is_deterministic_and_passes_validation_in_temp_dirs(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            dir_a = tmp_path / "primary"
            dir_b = tmp_path / "package"
            gen.write_calendars([dir_a, dir_b])
            errors, _ = val.validate_directories(dir_a, dir_b)
            self.assertEqual(errors, [])
            for market_id in val.EXPECTED_MARKETS:
                self.assertEqual(
                    (dir_a / f"{market_id}.json").read_bytes(),
                    (val.PRIMARY_CALENDAR_DIR / f"{market_id}.json").read_bytes(),
                )

    def test_cli_validator_exits_zero_on_repo_files(self) -> None:
        proc = subprocess.run(
            [sys.executable, str(SCRIPTS_DIR / "validate_calendars.py")],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=proc.stderr or proc.stdout)
        self.assertIn("PASSED", proc.stdout)


class MarketSpecificScheduleTests(unittest.TestCase):
    def test_common_metadata_and_sorted_unique_overrides(self) -> None:
        expected_meta = {
            "XSHG": ("Asia/Shanghai", "CNY", "A股", ["XSHG:INDEX:000001", "XSHE:INDEX:399001", "XSHE:INDEX:399006", "XSHG:INDEX:000300"]),
            "XHKG": ("Asia/Hong_Kong", "HKD", "港股", ["XHKG:INDEX:HSI", "XHKG:INDEX:HSTECH", "XHKG:INDEX:HSCEI"]),
            "XNAS": ("America/New_York", "USD", "美股", ["XNAS:INDEX:SPX", "XNAS:INDEX:IXIC", "XNAS:INDEX:NDX", "XNYS:INDEX:DJI"]),
            "XTKS": ("Asia/Tokyo", "JPY", "日股", ["XTKS:INDEX:N225", "XTKS:INDEX:TOPIX"]),
            "XKRX": ("Asia/Seoul", "KRW", "韩股", ["XKRX:INDEX:KS11", "XKRX:INDEX:KQ11"]),
        }
        for market_id, (tz, currency, short_code, indices) in expected_meta.items():
            data = _load_market(market_id)
            self.assertEqual(data["schemaVersion"], 1)
            self.assertEqual(data["calendarVersion"], "2026.12.07-v1")
            self.assertEqual(data["coverageStart"], "2026-01-01")
            self.assertEqual(data["coverageEnd"], "2027-12-31")
            self.assertEqual(data["verifiedUntil"], "2026-12-31")
            self.assertEqual(data["defaultWeekdays"], [1, 2, 3, 4, 5])
            self.assertEqual(data["timezone"], tz)
            self.assertEqual(data["currency"], currency)
            self.assertEqual(data["shortCode"], short_code)
            self.assertEqual(data["defaultIndices"], indices)

            dates = [item["date"] for item in data["dailyOverrides"]]
            self.assertEqual(dates, sorted(set(dates)))

    def test_xshg_adjusted_weekends_and_holidays(self) -> None:
        data = _load_market("XSHG")
        sessions = [(s["type"], s["startLocal"], s["endLocal"]) for s in data["defaultSessions"]]
        self.assertEqual(
            sessions,
            [
                ("OPENING_AUCTION", "09:15", "09:25"),
                ("REGULAR_AM", "09:30", "11:30"),
                ("LUNCH_BREAK", "11:30", "13:00"),
                ("REGULAR_PM", "13:00", "15:00"),
            ],
        )
        self.assertIn("14:57-15:00", data["notes"])

        overrides = _overrides_by_date(data)
        adj_2026 = ["2026-01-04", "2026-02-14", "2026-02-28", "2026-05-09", "2026-09-20", "2026-10-10"]
        adj_2027 = ["2027-01-31", "2027-02-14", "2027-05-08", "2027-09-26", "2027-10-09"]

        for d in adj_2026:
            self.assertIn(dt.date.fromisoformat(d).isoweekday(), (6, 7))
            self.assertEqual(overrides[d]["kind"], "ADJUSTED_WEEKEND_CLOSED")
            self.assertFalse(overrides[d]["provisional"])
            self.assertEqual(overrides[d]["sessions"], [])

        for d in adj_2027:
            self.assertIn(dt.date.fromisoformat(d).isoweekday(), (6, 7))
            self.assertEqual(overrides[d]["kind"], "ADJUSTED_WEEKEND_CLOSED")
            self.assertTrue(overrides[d]["provisional"])
            self.assertEqual(overrides[d]["sessions"], [])

        # Spot-check multi-day 2026 and 2027 holiday ranges
        for d in ("2026-02-15", "2026-02-23", "2026-10-01", "2026-10-07"):
            self.assertEqual(overrides[d]["kind"], "CLOSED_HOLIDAY")
            self.assertFalse(overrides[d]["provisional"])
        for d in ("2027-02-05", "2027-02-13", "2027-06-09", "2027-09-15", "2027-10-07"):
            self.assertEqual(overrides[d]["kind"], "CLOSED_HOLIDAY")
            self.assertTrue(overrides[d]["provisional"])

    def test_xhkg_cas_random_window_and_half_days(self) -> None:
        data = _load_market("XHKG")
        cas = data["defaultSessions"][-1]
        self.assertEqual(cas["type"], "CLOSING_AUCTION")
        self.assertEqual(cas["startLocal"], "16:00")
        self.assertEqual(cas["endLocal"], "16:10")
        self.assertEqual(cas["randomCloseEarliestLocal"], "16:08")
        self.assertEqual(cas["randomCloseLatestLocal"], "16:10")

        overrides = _overrides_by_date(data)
        self.assertEqual(overrides["2026-09-26"]["kind"], "CLOSED_HOLIDAY")
        for d, expected_provisional in (
            ("2026-02-16", False),
            ("2026-12-24", False),
            ("2026-12-31", False),
            ("2027-02-05", True),
            ("2027-12-24", True),
            ("2027-12-31", True),
        ):
            entry = overrides[d]
            self.assertEqual(entry["kind"], "EARLY_CLOSE")
            self.assertEqual(entry["provisional"], expected_provisional)
            self.assertEqual(len(entry["sessions"]), 2)
            self.assertEqual(entry["sessions"][0]["type"], "REGULAR_AM")
            self.assertEqual(entry["sessions"][0]["startLocal"], "09:30")
            self.assertEqual(entry["sessions"][0]["endLocal"], "12:00")
            half_cas = entry["sessions"][1]
            self.assertEqual(half_cas["type"], "CLOSING_AUCTION")
            self.assertEqual(half_cas["startLocal"], "12:00")
            self.assertEqual(half_cas["endLocal"], "12:10")
            self.assertEqual(half_cas["randomCloseEarliestLocal"], "12:08")
            self.assertEqual(half_cas["randomCloseLatestLocal"], "12:10")

    def test_xnas_regular_and_early_close_days(self) -> None:
        data = _load_market("XNAS")
        sessions = [(s["type"], s["startLocal"], s["endLocal"]) for s in data["defaultSessions"]]
        self.assertEqual(
            sessions,
            [
                ("PRE_MARKET", "04:00", "09:30"),
                ("REGULAR", "09:30", "16:00"),
                ("AFTER_HOURS", "16:00", "20:00"),
            ],
        )

        overrides = _overrides_by_date(data)
        for d in ("2026-11-27", "2026-12-24", "2027-11-26"):
            entry = overrides[d]
            self.assertEqual(entry["kind"], "EARLY_CLOSE")
            self.assertEqual(
                [(s["type"], s["startLocal"], s["endLocal"]) for s in entry["sessions"]],
                [
                    ("PRE_MARKET", "04:00", "09:30"),
                    ("REGULAR", "09:30", "13:00"),
                    ("AFTER_HOURS", "13:00", "17:00"),
                ],
            )
        self.assertEqual(overrides["2026-07-03"]["kind"], "CLOSED_HOLIDAY")
        self.assertEqual(overrides["2027-07-05"]["kind"], "CLOSED_HOLIDAY")
        self.assertEqual(overrides["2027-12-24"]["kind"], "CLOSED_HOLIDAY")

    def test_xtks_lunch_break_and_2026_2027_holidays(self) -> None:
        data = _load_market("XTKS")
        sessions = [(s["type"], s["startLocal"], s["endLocal"]) for s in data["defaultSessions"]]
        self.assertEqual(
            sessions,
            [
                ("REGULAR_AM", "09:00", "11:30"),
                ("LUNCH_BREAK", "11:30", "12:30"),
                ("REGULAR_PM", "12:30", "15:30"),
            ],
        )
        overrides = _overrides_by_date(data)
        self.assertEqual(len([d for d in overrides if d.startswith("2026-")]), 19)
        self.assertEqual(len([d for d in overrides if d.startswith("2027-")]), 17)
        self.assertEqual(overrides["2026-09-22"]["kind"], "CLOSED_HOLIDAY")
        self.assertFalse(overrides["2026-09-22"]["provisional"])
        self.assertTrue(overrides["2027-03-22"]["provisional"])

    def test_xkrx_no_lunch_break_and_csat_delayed_open(self) -> None:
        data = _load_market("XKRX")
        self.assertEqual(len(data["defaultSessions"]), 1)
        self.assertEqual(data["defaultSessions"][0]["type"], "REGULAR")
        self.assertEqual(data["defaultSessions"][0]["startLocal"], "09:00")
        self.assertEqual(data["defaultSessions"][0]["endLocal"], "15:30")

        overrides = _overrides_by_date(data)
        self.assertEqual(len([d for d in overrides if d.startswith("2026-")]), 16)
        self.assertEqual(len([d for d in overrides if d.startswith("2027-")]), 16)

        for d, expected_provisional in (("2026-11-19", False), ("2027-11-18", True)):
            entry = overrides[d]
            self.assertEqual(entry["kind"], "DELAYED_OPEN")
            self.assertEqual(entry["provisional"], expected_provisional)
            self.assertEqual(
                entry["sessions"],
                [
                    {
                        "type": "REGULAR",
                        "startLocal": "10:00",
                        "endLocal": "16:30",
                        "crossesMidnight": False,
                    }
                ],
            )


class ValidatorFailureDetectionTests(unittest.TestCase):
    def test_sha256_tamper_detection(self) -> None:
        tampered = copy.deepcopy(_load_market("XNAS"))
        tampered["notes"] = tampered["notes"] + " (tampered)"
        errors, _ = val.validate_calendar_data(tampered, expected_market_id="XNAS")
        self.assertTrue(any("sha256 mismatch" in e for e in errors), errors)

    def test_cli_returns_nonzero_on_tampered_file_and_byte_mismatch(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            dir_a = tmp_path / "primary"
            dir_b = tmp_path / "package"
            gen.write_calendars([dir_a, dir_b])

            # Introduce formatting-only difference in package mirror -> byte mismatch
            mirror_xnas = dir_b / "XNAS.json"
            mirror_xnas.write_text(mirror_xnas.read_text(encoding="utf-8") + " ", encoding="utf-8")

            proc = subprocess.run(
                [
                    sys.executable,
                    str(SCRIPTS_DIR / "validate_calendars.py"),
                    "--primary-dir",
                    str(dir_a),
                    "--package-dir",
                    str(dir_b),
                ],
                cwd=str(REPO_ROOT),
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("Byte mismatch", proc.stderr)

    def test_rejects_overlapping_sessions_and_span_over_24h(self) -> None:
        bad = copy.deepcopy(_load_market("XKRX"))
        bad["defaultSessions"] = [
            {"type": "REGULAR_AM", "startLocal": "09:00", "endLocal": "12:00", "crossesMidnight": False},
            {"type": "REGULAR_PM", "startLocal": "11:30", "endLocal": "15:00", "crossesMidnight": False},
        ]
        bad["sha256"] = val.compute_canonical_sha256(bad)
        errors, _ = val.validate_calendar_data(bad)
        self.assertTrue(any("overlap" in e for e in errors), errors)

        over_24h = copy.deepcopy(_load_market("XNAS"))
        over_24h["defaultSessions"] = [
            {"type": "PRE_MARKET", "startLocal": "01:00", "endLocal": "10:00", "crossesMidnight": False},
            {"type": "AFTER_HOURS", "startLocal": "20:00", "endLocal": "02:00", "crossesMidnight": True},
        ]
        over_24h["sha256"] = val.compute_canonical_sha256(over_24h)
        errors_24h, _ = val.validate_calendar_data(over_24h)
        self.assertTrue(any("24h" in e for e in errors_24h), errors_24h)

    def test_rejects_invalid_timezone_in_both_zoneinfo_and_fallback_modes(self) -> None:
        for invalid_tz in ("Mars/Olympus", "Asia/Beijing", "UTC+8", "America"):
            bad = copy.deepcopy(_load_market("XNAS"))
            bad["timezone"] = invalid_tz
            bad["sha256"] = val.compute_canonical_sha256(bad)
            errors, _ = val.validate_calendar_data(bad)
            self.assertTrue(
                any("timezone" in e for e in errors),
                f"Expected timezone error for {invalid_tz}, got {errors}",
            )

        # Also simulate populated tzdb where ZoneInfo rejects an unknown zone directly
        with mock.patch("zoneinfo.available_timezones", return_value={"America/New_York", "Asia/Shanghai"}):
            with mock.patch("zoneinfo.ZoneInfo", side_effect=zoneinfo.ZoneInfoNotFoundError("not found")):
                errors: list[str] = []
                val.validate_timezone("Mars/Olympus", errors)
                self.assertTrue(any("not a recognized IANA timezone" in e for e in errors), errors)

    def test_rejects_unsorted_duplicate_overrides_and_invalid_cas_window(self) -> None:
        unsorted = copy.deepcopy(_load_market("XTKS"))
        unsorted["dailyOverrides"][0], unsorted["dailyOverrides"][1] = (
            unsorted["dailyOverrides"][1],
            unsorted["dailyOverrides"][0],
        )
        unsorted["sha256"] = val.compute_canonical_sha256(unsorted)
        errors_unsorted, _ = val.validate_calendar_data(unsorted)
        self.assertTrue(any("not sorted ascending" in e for e in errors_unsorted), errors_unsorted)

        bad_cas = copy.deepcopy(_load_market("XHKG"))
        bad_cas["defaultSessions"][-1]["randomCloseEarliestLocal"] = "16:12"
        bad_cas["sha256"] = val.compute_canonical_sha256(bad_cas)
        errors_cas, _ = val.validate_calendar_data(bad_cas)
        self.assertTrue(any("random close window" in e for e in errors_cas), errors_cas)

    def test_rejects_wrong_schema_version_and_non_weekend_adjusted_override(self) -> None:
        bad = copy.deepcopy(_load_market("XSHG"))
        bad["schemaVersion"] = 2
        bad["dailyOverrides"][0]["kind"] = "ADJUSTED_WEEKEND_CLOSED"  # 2026-01-01 is Thursday
        bad["sha256"] = val.compute_canonical_sha256(bad)
        errors, _ = val.validate_calendar_data(bad)
        self.assertTrue(any("schemaVersion" in e for e in errors), errors)
        self.assertTrue(any("non-weekend" in e for e in errors), errors)


if __name__ == "__main__":
    unittest.main()
