#!/usr/bin/env python3
"""Generate verified MarketWrist exchange calendar JSON files (2026-2027).

Outputs identical UTF-8 JSON files to:
- Resources/Calendars/<MARKET>.json
- Packages/MarketCore/Sources/MarketCore/Resources/Calendars/<MARKET>.json

Uses only the Python standard library.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
from pathlib import Path
from typing import Any

SCHEMA_VERSION = 1
CALENDAR_VERSION = "2026.12.07-v1"
COVERAGE_START = "2026-01-01"
COVERAGE_END = "2027-12-31"
VERIFIED_UNTIL = "2026-12-31"
DEFAULT_WEEKDAYS = [1, 2, 3, 4, 5]

REPO_ROOT = Path(__file__).resolve().parent.parent
PRIMARY_OUTPUT_DIR = REPO_ROOT / "Resources" / "Calendars"
PACKAGE_OUTPUT_DIR = (
    REPO_ROOT
    / "Packages"
    / "MarketCore"
    / "Sources"
    / "MarketCore"
    / "Resources"
    / "Calendars"
)


def compute_sha256(payload: dict[str, Any]) -> str:
    """Compute canonical UTF-8 SHA-256 hex digest excluding the 'sha256' key."""
    payload_without_sha = {k: v for k, v in payload.items() if k != "sha256"}
    canonical = json.dumps(
        payload_without_sha,
        sort_keys=True,
        ensure_ascii=False,
        separators=(",", ":"),
    ).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()


def _session(
    session_type: str,
    start_local: str,
    end_local: str,
    *,
    crosses_midnight: bool = False,
    random_close_earliest: str | None = None,
    random_close_latest: str | None = None,
) -> dict[str, Any]:
    item: dict[str, Any] = {
        "type": session_type,
        "startLocal": start_local,
        "endLocal": end_local,
        "crossesMidnight": crosses_midnight,
    }
    if random_close_earliest is not None:
        item["randomCloseEarliestLocal"] = random_close_earliest
    if random_close_latest is not None:
        item["randomCloseLatestLocal"] = random_close_latest
    return item


def _holiday_range(
    start_date: str,
    end_date: str,
    reason_zh: str,
    reason_en: str,
    *,
    provisional: bool,
    kind: str = "CLOSED_HOLIDAY",
) -> list[dict[str, Any]]:
    start = dt.date.fromisoformat(start_date)
    end = dt.date.fromisoformat(end_date)
    if end < start:
        raise ValueError(f"Invalid holiday range: {start_date} > {end_date}")
    entries: list[dict[str, Any]] = []
    cur = start
    while cur <= end:
        entries.append(
            {
                "date": cur.isoformat(),
                "kind": kind,
                "reasonZh": reason_zh,
                "reasonEn": reason_en,
                "provisional": provisional,
                "sessions": [],
            }
        )
        cur += dt.timedelta(days=1)
    return entries


def _single_override(
    date_str: str,
    kind: str,
    reason_zh: str,
    reason_en: str,
    *,
    provisional: bool,
    sessions: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    # Validate ISO date format eagerly during generation.
    dt.date.fromisoformat(date_str)
    return {
        "date": date_str,
        "kind": kind,
        "reasonZh": reason_zh,
        "reasonEn": reason_en,
        "provisional": provisional,
        "sessions": sessions if sessions is not None else [],
    }


def _normalize_overrides(overrides: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Verify date uniqueness and return overrides sorted strictly ascending by date."""
    seen: dict[str, dict[str, Any]] = {}
    for entry in overrides:
        date_str = entry["date"]
        if date_str in seen:
            raise ValueError(f"Duplicate dailyOverride date detected: {date_str}")
        seen[date_str] = entry
    return [seen[d] for d in sorted(seen.keys())]


def _build_xshg() -> dict[str, Any]:
    overrides: list[dict[str, Any]] = []
    # 2026 official SSE/SZSE closures (provisional=False)
    overrides.extend(_holiday_range("2026-01-01", "2026-01-03", "元旦休市", "New Year's Day Holiday", provisional=False))
    overrides.append(_single_override("2026-01-04", "ADJUSTED_WEEKEND_CLOSED", "元旦调休周末，交易所不开市", "Adjusted Weekend (Sunday) - Exchange Closed", provisional=False))
    overrides.append(_single_override("2026-02-14", "ADJUSTED_WEEKEND_CLOSED", "春节调休周末，交易所不开市", "Adjusted Weekend (Saturday) - Exchange Closed", provisional=False))
    overrides.extend(_holiday_range("2026-02-15", "2026-02-23", "春节休市", "Spring Festival Holiday", provisional=False))
    overrides.append(_single_override("2026-02-28", "ADJUSTED_WEEKEND_CLOSED", "春节调休周末，交易所不开市", "Adjusted Weekend (Saturday) - Exchange Closed", provisional=False))
    overrides.extend(_holiday_range("2026-04-04", "2026-04-06", "清明节休市", "Qingming Festival Holiday", provisional=False))
    overrides.extend(_holiday_range("2026-05-01", "2026-05-05", "劳动节休市", "Labour Day Holiday", provisional=False))
    overrides.append(_single_override("2026-05-09", "ADJUSTED_WEEKEND_CLOSED", "劳动节调休周末，交易所不开市", "Adjusted Weekend (Saturday) - Exchange Closed", provisional=False))
    overrides.extend(_holiday_range("2026-06-19", "2026-06-21", "端午节休市", "Dragon Boat Festival Holiday", provisional=False))
    overrides.append(_single_override("2026-09-20", "ADJUSTED_WEEKEND_CLOSED", "中秋节调休周末，交易所不开市", "Adjusted Weekend (Sunday) - Exchange Closed", provisional=False))
    overrides.extend(_holiday_range("2026-09-25", "2026-09-27", "中秋节休市", "Mid-Autumn Festival Holiday", provisional=False))
    overrides.extend(_holiday_range("2026-10-01", "2026-10-07", "国庆节休市", "National Day Holiday", provisional=False))
    overrides.append(_single_override("2026-10-10", "ADJUSTED_WEEKEND_CLOSED", "国庆节调休周末，交易所不开市", "Adjusted Weekend (Saturday) - Exchange Closed", provisional=False))

    # 2027 projected schedule (provisional=True)
    overrides.extend(_holiday_range("2027-01-01", "2027-01-03", "元旦休市（预计）", "New Year's Day Holiday (Provisional)", provisional=True))
    overrides.append(_single_override("2027-01-31", "ADJUSTED_WEEKEND_CLOSED", "春节调休周末，交易所永不开市（预计）", "Adjusted Weekend (Sunday) - Exchange Closed (Provisional)", provisional=True))
    overrides.extend(_holiday_range("2027-02-05", "2027-02-13", "春节休市（预计）", "Spring Festival Holiday (Provisional)", provisional=True))
    overrides.append(_single_override("2027-02-14", "ADJUSTED_WEEKEND_CLOSED", "春节调休周末，交易所永不开市（预计）", "Adjusted Weekend (Sunday) - Exchange Closed (Provisional)", provisional=True))
    overrides.extend(_holiday_range("2027-04-03", "2027-04-05", "清明节休市（预计）", "Qingming Festival Holiday (Provisional)", provisional=True))
    overrides.extend(_holiday_range("2027-05-01", "2027-05-05", "劳动节休市（预计）", "Labour Day Holiday (Provisional)", provisional=True))
    overrides.append(_single_override("2027-05-08", "ADJUSTED_WEEKEND_CLOSED", "劳动节调休周末，交易所永不开市（预计）", "Adjusted Weekend (Saturday) - Exchange Closed (Provisional)", provisional=True))
    overrides.append(_single_override("2027-06-09", "CLOSED_HOLIDAY", "端午节休市（预计）", "Dragon Boat Festival Holiday (Provisional)", provisional=True))
    overrides.append(_single_override("2027-09-15", "CLOSED_HOLIDAY", "中秋节休市（预计）", "Mid-Autumn Festival Holiday (Provisional)", provisional=True))
    overrides.append(_single_override("2027-09-26", "ADJUSTED_WEEKEND_CLOSED", "国庆节调休周末，交易所永不开市（预计）", "Adjusted Weekend (Sunday) - Exchange Closed (Provisional)", provisional=True))
    overrides.extend(_holiday_range("2027-10-01", "2027-10-07", "国庆节休市（预计）", "National Day Holiday (Provisional)", provisional=True))
    overrides.append(_single_override("2027-10-09", "ADJUSTED_WEEKEND_CLOSED", "国庆节调休周末，交易所永不开市（预计）", "Adjusted Weekend (Saturday) - Exchange Closed (Provisional)", provisional=True))

    return {
        "schemaVersion": SCHEMA_VERSION,
        "marketId": "XSHG",
        "displayNameZh": "A股（沪深）",
        "displayNameEn": "China A-Shares (SSE / SZSE)",
        "shortCode": "A股",
        "timezone": "Asia/Shanghai",
        "currency": "CNY",
        "calendarVersion": CALENDAR_VERSION,
        "coverageStart": COVERAGE_START,
        "coverageEnd": COVERAGE_END,
        "verifiedUntil": VERIFIED_UNTIL,
        "source": "2026年依据上交所/深交所官方休市公告及国务院办公厅节假日安排核实；2027年按法定节假日惯例推算并标记 provisional=true。",
        "notes": "09:15-09:25 为开盘集合竞价，09:25-09:30 为撮合过渡静默期；14:57-15:00 收盘集合竞价纳入常规午市（13:00-15:00 REGULAR_PM）；中国证券市场周末及调休补班日均不开市。",
        "defaultWeekdays": list(DEFAULT_WEEKDAYS),
        "defaultSessions": [
            _session("OPENING_AUCTION", "09:15", "09:25"),
            _session("REGULAR_AM", "09:30", "11:30"),
            _session("LUNCH_BREAK", "11:30", "13:00"),
            _session("REGULAR_PM", "13:00", "15:00"),
        ],
        "dailyOverrides": _normalize_overrides(overrides),
        "defaultIndices": [
            "XSHG:INDEX:000001",
            "XSHE:INDEX:399001",
            "XSHE:INDEX:399006",
            "XSHG:INDEX:000300",
        ],
    }


def _build_xhkg() -> dict[str, Any]:
    half_day_sessions = [
        _session("REGULAR_AM", "09:30", "12:00"),
        _session(
            "CLOSING_AUCTION",
            "12:00",
            "12:10",
            random_close_earliest="12:08",
            random_close_latest="12:10",
        ),
    ]
    overrides: list[dict[str, Any]] = [
        # 2026 HKEX official closures & half-day eves (provisional=False)
        _single_override("2026-01-01", "CLOSED_HOLIDAY", "元旦", "New Year's Day", provisional=False),
        _single_override("2026-02-16", "EARLY_CLOSE", "农历新年前夕（半日市）", "Eve of Lunar New Year (Half-day Trading)", provisional=False, sessions=half_day_sessions),
        _single_override("2026-02-17", "CLOSED_HOLIDAY", "农历年初一", "Lunar New Year's Day", provisional=False),
        _single_override("2026-02-18", "CLOSED_HOLIDAY", "农历年初二", "Second Day of Lunar New Year", provisional=False),
        _single_override("2026-02-19", "CLOSED_HOLIDAY", "农历年初三", "Third Day of Lunar New Year", provisional=False),
        _single_override("2026-04-03", "CLOSED_HOLIDAY", "耶稣受难节", "Good Friday", provisional=False),
        _single_override("2026-04-06", "CLOSED_HOLIDAY", "复活节星期一", "Easter Monday", provisional=False),
        _single_override("2026-04-07", "CLOSED_HOLIDAY", "清明节翌日补假", "Day Following Ching Ming Festival", provisional=False),
        _single_override("2026-05-01", "CLOSED_HOLIDAY", "劳动节", "Labour Day", provisional=False),
        _single_override("2026-05-25", "CLOSED_HOLIDAY", "佛诞翌日补假", "Day Following Buddha's Birthday", provisional=False),
        _single_override("2026-06-19", "CLOSED_HOLIDAY", "端午节", "Tuen Ng Festival", provisional=False),
        _single_override("2026-07-01", "CLOSED_HOLIDAY", "香港特别行政区成立纪念日", "HKSAR Establishment Day", provisional=False),
        _single_override("2026-09-26", "CLOSED_HOLIDAY", "中秋节翌日", "Day Following Mid-Autumn Festival", provisional=False),
        _single_override("2026-10-01", "CLOSED_HOLIDAY", "国庆日", "National Day", provisional=False),
        _single_override("2026-10-19", "CLOSED_HOLIDAY", "重阳节翌日补假", "Day Following Chung Yeung Festival", provisional=False),
        _single_override("2026-12-24", "EARLY_CLOSE", "圣诞节前夕（半日市）", "Christmas Eve (Half-day Trading)", provisional=False, sessions=half_day_sessions),
        _single_override("2026-12-25", "CLOSED_HOLIDAY", "圣诞节", "Christmas Day", provisional=False),
        _single_override("2026-12-31", "EARLY_CLOSE", "元旦前夕（半日市）", "New Year's Eve (Half-day Trading)", provisional=False, sessions=half_day_sessions),
        # 2027 HK gazetted general holidays (provisional=False) & half-day eves (provisional=True)
        _single_override("2027-01-01", "CLOSED_HOLIDAY", "元旦", "New Year's Day", provisional=False),
        _single_override("2027-02-05", "EARLY_CLOSE", "农历新年前夕（半日市，待通告确认）", "Eve of Lunar New Year (Half-day Trading, Provisional)", provisional=True, sessions=half_day_sessions),
        _single_override("2027-02-08", "CLOSED_HOLIDAY", "农历年初三", "Third Day of Lunar New Year", provisional=False),
        _single_override("2027-02-09", "CLOSED_HOLIDAY", "农历年初四补假", "Fourth Day of Lunar New Year (Substitute)", provisional=False),
        _single_override("2027-03-26", "CLOSED_HOLIDAY", "耶稣受难节", "Good Friday", provisional=False),
        _single_override("2027-03-29", "CLOSED_HOLIDAY", "复活节星期一", "Easter Monday", provisional=False),
        _single_override("2027-04-05", "CLOSED_HOLIDAY", "清明节", "Ching Ming Festival", provisional=False),
        _single_override("2027-05-13", "CLOSED_HOLIDAY", "佛诞", "Buddha's Birthday", provisional=False),
        _single_override("2027-06-09", "CLOSED_HOLIDAY", "端午节", "Tuen Ng Festival", provisional=False),
        _single_override("2027-07-01", "CLOSED_HOLIDAY", "香港特别行政区成立纪念日", "HKSAR Establishment Day", provisional=False),
        _single_override("2027-09-16", "CLOSED_HOLIDAY", "中秋节翌日", "Day Following Mid-Autumn Festival", provisional=False),
        _single_override("2027-10-01", "CLOSED_HOLIDAY", "国庆日", "National Day", provisional=False),
        _single_override("2027-10-08", "CLOSED_HOLIDAY", "重阳节", "Chung Yeung Festival", provisional=False),
        _single_override("2027-12-24", "EARLY_CLOSE", "圣诞节前夕（半日市，待通告确认）", "Christmas Eve (Half-day Trading, Provisional)", provisional=True, sessions=half_day_sessions),
        _single_override("2027-12-27", "CLOSED_HOLIDAY", "圣诞节后第一个周日补假", "First Weekday After Christmas Day", provisional=False),
        _single_override("2027-12-31", "EARLY_CLOSE", "元旦前夕（半日市，待通告确认）", "New Year's Eve (Half-day Trading, Provisional)", provisional=True, sessions=half_day_sessions),
    ]

    return {
        "schemaVersion": SCHEMA_VERSION,
        "marketId": "XHKG",
        "displayNameZh": "港股（HKEX）",
        "displayNameEn": "Hong Kong Equities (HKEX)",
        "shortCode": "港股",
        "timezone": "Asia/Hong_Kong",
        "currency": "HKD",
        "calendarVersion": CALENDAR_VERSION,
        "coverageStart": COVERAGE_START,
        "coverageEnd": COVERAGE_END,
        "verifiedUntil": VERIFIED_UNTIL,
        "source": "2026年依据港交所（HKEX）官方交易日历及香港政府宪报公众假期核实；2027年法定公众假期依宪报固定日期设为 provisional=false，半日市按港交所惯例标注 provisional=true。",
        "notes": "常规市收盘竞价（CAS）为 16:00-16:10，于 16:08-16:10 之间随机收市；半日市于 12:00 结束早市并于 12:00-12:10 进入 CAS（12:08-12:10 随机收市），不设午休与下午交易。",
        "defaultWeekdays": list(DEFAULT_WEEKDAYS),
        "defaultSessions": [
            _session("REGULAR_AM", "09:30", "12:00"),
            _session("LUNCH_BREAK", "12:00", "13:00"),
            _session("REGULAR_PM", "13:00", "16:00"),
            _session(
                "CLOSING_AUCTION",
                "16:00",
                "16:10",
                random_close_earliest="16:08",
                random_close_latest="16:10",
            ),
        ],
        "dailyOverrides": _normalize_overrides(overrides),
        "defaultIndices": [
            "XHKG:INDEX:HSI",
            "XHKG:INDEX:HSTECH",
            "XHKG:INDEX:HSCEI",
        ],
    }


def _build_xnas() -> dict[str, Any]:
    early_close_sessions = [
        _session("PRE_MARKET", "04:00", "09:30"),
        _session("REGULAR", "09:30", "13:00"),
        _session("AFTER_HOURS", "13:00", "17:00"),
    ]
    overrides: list[dict[str, Any]] = [
        # 2026 NYSE/Nasdaq holidays & early closes (provisional=False)
        _single_override("2026-01-01", "CLOSED_HOLIDAY", "新年", "New Year's Day", provisional=False),
        _single_override("2026-01-19", "CLOSED_HOLIDAY", "马丁·路德·金纪念日", "Martin Luther King Jr. Day", provisional=False),
        _single_override("2026-02-16", "CLOSED_HOLIDAY", "总统日", "Washington's Birthday", provisional=False),
        _single_override("2026-04-03", "CLOSED_HOLIDAY", "耶稣受难日", "Good Friday", provisional=False),
        _single_override("2026-05-25", "CLOSED_HOLIDAY", "阵亡将士纪念日", "Memorial Day", provisional=False),
        _single_override("2026-06-19", "CLOSED_HOLIDAY", "六月节", "Juneteenth National Independence Day", provisional=False),
        _single_override("2026-07-03", "CLOSED_HOLIDAY", "美国独立日补休", "Independence Day (Observed)", provisional=False),
        _single_override("2026-09-07", "CLOSED_HOLIDAY", "劳动节", "Labor Day", provisional=False),
        _single_override("2026-11-26", "CLOSED_HOLIDAY", "感恩节", "Thanksgiving Day", provisional=False),
        _single_override("2026-11-27", "EARLY_CLOSE", "感恩节次日提前收盘（常规盘 13:00 ET 结束）", "Day After Thanksgiving (Early Close 13:00 ET)", provisional=False, sessions=early_close_sessions),
        _single_override("2026-12-24", "EARLY_CLOSE", "平安夜提前收盘（常规盘 13:00 ET 结束）", "Christmas Eve (Early Close 13:00 ET)", provisional=False, sessions=early_close_sessions),
        _single_override("2026-12-25", "CLOSED_HOLIDAY", "圣诞节", "Christmas Day", provisional=False),
        # 2027 NYSE/Nasdaq published holidays & early close (provisional=False)
        _single_override("2027-01-01", "CLOSED_HOLIDAY", "新年", "New Year's Day", provisional=False),
        _single_override("2027-01-18", "CLOSED_HOLIDAY", "马丁·路德·金纪念日", "Martin Luther King Jr. Day", provisional=False),
        _single_override("2027-02-15", "CLOSED_HOLIDAY", "总统日", "Washington's Birthday", provisional=False),
        _single_override("2027-03-26", "CLOSED_HOLIDAY", "耶稣受难日", "Good Friday", provisional=False),
        _single_override("2027-05-31", "CLOSED_HOLIDAY", "阵亡将士纪念日", "Memorial Day", provisional=False),
        _single_override("2027-06-18", "CLOSED_HOLIDAY", "六月节补休", "Juneteenth National Independence Day (Observed)", provisional=False),
        _single_override("2027-07-05", "CLOSED_HOLIDAY", "美国独立日补休", "Independence Day (Observed)", provisional=False),
        _single_override("2027-09-06", "CLOSED_HOLIDAY", "劳动节", "Labor Day", provisional=False),
        _single_override("2027-11-25", "CLOSED_HOLIDAY", "感恩节", "Thanksgiving Day", provisional=False),
        _single_override("2027-11-26", "EARLY_CLOSE", "感恩节次日提前收盘（常规盘 13:00 ET 结束）", "Day After Thanksgiving (Early Close 13:00 ET)", provisional=False, sessions=early_close_sessions),
        _single_override("2027-12-24", "CLOSED_HOLIDAY", "圣诞节补休", "Christmas Day (Observed)", provisional=False),
    ]

    return {
        "schemaVersion": SCHEMA_VERSION,
        "marketId": "XNAS",
        "displayNameZh": "美股（NYSE/Nasdaq）",
        "displayNameEn": "US Equities (NYSE / Nasdaq)",
        "shortCode": "美股",
        "timezone": "America/New_York",
        "currency": "USD",
        "calendarVersion": CALENDAR_VERSION,
        "coverageStart": COVERAGE_START,
        "coverageEnd": COVERAGE_END,
        "verifiedUntil": VERIFIED_UNTIL,
        "source": "依据 NYSE Rule 7.2 与 Nasdaq 官方公布的 2026–2027 年休市及提前收盘日历生成。",
        "notes": "采用 America/New_York 时区自动适配美东夏令时（EDT）与冬令时（EST）。标准日包含盘前 04:00-09:30、常规 09:30-16:00、盘后 16:00-20:00；依据纳斯达克 23/5 交易规则（ETA2026-77，2026-12-06 起生效），每日 20:00-21:00 ET 为全行业暂停窗口，夜盘为 21:00-04:00 ET（周日 21:00 ET 起至周五 20:00 ET）；提前收盘日为盘前 04:00-09:30、常规 09:30-13:00、盘后 13:00-17:00。",
        "defaultWeekdays": list(DEFAULT_WEEKDAYS),
        "defaultSessions": [
            _session("PRE_MARKET", "04:00", "09:30"),
            _session("REGULAR", "09:30", "16:00"),
            _session("AFTER_HOURS", "16:00", "20:00"),
        ],
        "dailyOverrides": _normalize_overrides(overrides),
        "defaultIndices": [
            "XNAS:INDEX:SPX",
            "XNAS:INDEX:IXIC",
            "XNAS:INDEX:NDX",
            "XNYS:INDEX:DJI",
        ],
    }


def _build_xtks() -> dict[str, Any]:
    overrides: list[dict[str, Any]] = [
        # 2026 JPX/TSE official holidays (provisional=False)
        _single_override("2026-01-01", "CLOSED_HOLIDAY", "元旦", "New Year's Day", provisional=False),
        _single_override("2026-01-02", "CLOSED_HOLIDAY", "交易所新年休市（1月2日）", "Market Holiday (Jan 2)", provisional=False),
        _single_override("2026-01-12", "CLOSED_HOLIDAY", "成人之日", "Coming of Age Day", provisional=False),
        _single_override("2026-02-11", "CLOSED_HOLIDAY", "建国纪念之日", "National Foundation Day", provisional=False),
        _single_override("2026-02-23", "CLOSED_HOLIDAY", "天皇诞生日", "Emperor's Birthday", provisional=False),
        _single_override("2026-03-20", "CLOSED_HOLIDAY", "春分之日", "Vernal Equinox Day", provisional=False),
        _single_override("2026-04-29", "CLOSED_HOLIDAY", "昭和之日", "Showa Day", provisional=False),
        _single_override("2026-05-04", "CLOSED_HOLIDAY", "绿之日", "Greenery Day", provisional=False),
        _single_override("2026-05-05", "CLOSED_HOLIDAY", "儿童之日", "Children's Day", provisional=False),
        _single_override("2026-05-06", "CLOSED_HOLIDAY", "宪法纪念日补休", "Constitution Memorial Day (Observed)", provisional=False),
        _single_override("2026-07-20", "CLOSED_HOLIDAY", "海之日", "Marine Day", provisional=False),
        _single_override("2026-08-11", "CLOSED_HOLIDAY", "山之日", "Mountain Day", provisional=False),
        _single_override("2026-09-21", "CLOSED_HOLIDAY", "敬老之日", "Respect for the Aged Day", provisional=False),
        _single_override("2026-09-22", "CLOSED_HOLIDAY", "国民休息日", "Citizens' Holiday", provisional=False),
        _single_override("2026-09-23", "CLOSED_HOLIDAY", "秋分之日", "Autumnal Equinox Day", provisional=False),
        _single_override("2026-10-12", "CLOSED_HOLIDAY", "体育之日", "Sports Day", provisional=False),
        _single_override("2026-11-03", "CLOSED_HOLIDAY", "文化之日", "Culture Day", provisional=False),
        _single_override("2026-11-23", "CLOSED_HOLIDAY", "勤劳感谢之日", "Labour Thanksgiving Day", provisional=False),
        _single_override("2026-12-31", "CLOSED_HOLIDAY", "年末休市（大晦日）", "Market Holiday (New Year's Eve)", provisional=False),
        # 2027 projected JPX holidays (provisional=True)
        _single_override("2027-01-01", "CLOSED_HOLIDAY", "元旦（预计）", "New Year's Day (Provisional)", provisional=True),
        _single_override("2027-01-11", "CLOSED_HOLIDAY", "成人之日（预计）", "Coming of Age Day (Provisional)", provisional=True),
        _single_override("2027-02-11", "CLOSED_HOLIDAY", "建国纪念之日（预计）", "National Foundation Day (Provisional)", provisional=True),
        _single_override("2027-02-23", "CLOSED_HOLIDAY", "天皇诞生日（预计）", "Emperor's Birthday (Provisional)", provisional=True),
        _single_override("2027-03-22", "CLOSED_HOLIDAY", "春分之日补休（预计）", "Vernal Equinox Day Observed (Provisional)", provisional=True),
        _single_override("2027-04-29", "CLOSED_HOLIDAY", "昭和之日（预计）", "Showa Day (Provisional)", provisional=True),
        _single_override("2027-05-03", "CLOSED_HOLIDAY", "宪法纪念日（预计）", "Constitution Memorial Day (Provisional)", provisional=True),
        _single_override("2027-05-04", "CLOSED_HOLIDAY", "绿之日（预计）", "Greenery Day (Provisional)", provisional=True),
        _single_override("2027-05-05", "CLOSED_HOLIDAY", "儿童之日（预计）", "Children's Day (Provisional)", provisional=True),
        _single_override("2027-07-19", "CLOSED_HOLIDAY", "海之日（预计）", "Marine Day (Provisional)", provisional=True),
        _single_override("2027-08-11", "CLOSED_HOLIDAY", "山之日（预计）", "Mountain Day (Provisional)", provisional=True),
        _single_override("2027-09-20", "CLOSED_HOLIDAY", "敬老之日（预计）", "Respect for the Aged Day (Provisional)", provisional=True),
        _single_override("2027-09-23", "CLOSED_HOLIDAY", "秋分之日（预计）", "Autumnal Equinox Day (Provisional)", provisional=True),
        _single_override("2027-10-11", "CLOSED_HOLIDAY", "体育之日（预计）", "Sports Day (Provisional)", provisional=True),
        _single_override("2027-11-03", "CLOSED_HOLIDAY", "文化之日（预计）", "Culture Day (Provisional)", provisional=True),
        _single_override("2027-11-23", "CLOSED_HOLIDAY", "勤劳感谢之日（预计）", "Labour Thanksgiving Day (Provisional)", provisional=True),
        _single_override("2027-12-31", "CLOSED_HOLIDAY", "年末休市（大晦日，预计）", "Market Holiday (New Year's Eve, Provisional)", provisional=True),
    ]

    return {
        "schemaVersion": SCHEMA_VERSION,
        "marketId": "XTKS",
        "displayNameZh": "日股（JPX/TSE）",
        "displayNameEn": "Japan Equities (JPX / TSE)",
        "shortCode": "日股",
        "timezone": "Asia/Tokyo",
        "currency": "JPY",
        "calendarVersion": CALENDAR_VERSION,
        "coverageStart": COVERAGE_START,
        "coverageEnd": COVERAGE_END,
        "verifiedUntil": VERIFIED_UNTIL,
        "source": "2026年依据日本交易所集团（JPX/TSE）官方休市日历及日本国民祝日法核实；2027年依据祝日法及交易所惯例推算并标记 provisional=true。",
        "notes": "东证现股交易时段为早市 09:00-11:30、午休 11:30-12:30、午市 12:30-15:30（含 15:25-15:30 收盘集合竞价）；年末 12 月 31 日及新年 1 月 2 日—3 日休市。",
        "defaultWeekdays": list(DEFAULT_WEEKDAYS),
        "defaultSessions": [
            _session("REGULAR_AM", "09:00", "11:30"),
            _session("LUNCH_BREAK", "11:30", "12:30"),
            _session("REGULAR_PM", "12:30", "15:30"),
        ],
        "dailyOverrides": _normalize_overrides(overrides),
        "defaultIndices": [
            "XTKS:INDEX:N225",
            "XTKS:INDEX:TOPIX",
        ],
    }


def _build_xkrx() -> dict[str, Any]:
    csat_sessions = [_session("REGULAR", "10:00", "16:30")]
    overrides: list[dict[str, Any]] = [
        # 2026 KRX official closures & CSAT delayed open (provisional=False)
        _single_override("2026-01-01", "CLOSED_HOLIDAY", "新年", "New Year's Day", provisional=False),
        _single_override("2026-02-16", "CLOSED_HOLIDAY", "韩国春节假期", "Seollal (Lunar New Year) Holiday", provisional=False),
        _single_override("2026-02-17", "CLOSED_HOLIDAY", "韩国春节", "Seollal (Lunar New Year)", provisional=False),
        _single_override("2026-02-18", "CLOSED_HOLIDAY", "韩国春节假期", "Seollal (Lunar New Year) Holiday", provisional=False),
        _single_override("2026-03-02", "CLOSED_HOLIDAY", "三一节补休", "Independence Movement Day (Observed)", provisional=False),
        _single_override("2026-05-01", "CLOSED_HOLIDAY", "劳动节", "Labour Day", provisional=False),
        _single_override("2026-05-05", "CLOSED_HOLIDAY", "儿童节", "Children's Day", provisional=False),
        _single_override("2026-05-25", "CLOSED_HOLIDAY", "佛诞日补休", "Buddha's Birthday (Observed)", provisional=False),
        _single_override("2026-08-17", "CLOSED_HOLIDAY", "光复节补休", "Liberation Day (Observed)", provisional=False),
        _single_override("2026-09-24", "CLOSED_HOLIDAY", "中秋节假期", "Chuseok Holiday", provisional=False),
        _single_override("2026-09-25", "CLOSED_HOLIDAY", "中秋节", "Chuseok", provisional=False),
        _single_override("2026-10-05", "CLOSED_HOLIDAY", "开天节补休", "National Foundation Day (Observed)", provisional=False),
        _single_override("2026-10-09", "CLOSED_HOLIDAY", "韩文日", "Hangul Day", provisional=False),
        _single_override("2026-11-19", "DELAYED_OPEN", "韩国高考日（CSAT）延后至 10:00 开盘、16:30 收盘", "CSAT Exam Day (Delayed Open 10:00-16:30 KST)", provisional=False, sessions=csat_sessions),
        _single_override("2026-12-25", "CLOSED_HOLIDAY", "圣诞节", "Christmas Day", provisional=False),
        _single_override("2026-12-31", "CLOSED_HOLIDAY", "年末休市", "Year-End Market Holiday", provisional=False),
        # 2027 projected KRX holidays & CSAT delayed open (provisional=True)
        _single_override("2027-01-01", "CLOSED_HOLIDAY", "新年（预计）", "New Year's Day (Provisional)", provisional=True),
        _single_override("2027-02-08", "CLOSED_HOLIDAY", "韩国春节假期（预计）", "Seollal Holiday (Provisional)", provisional=True),
        _single_override("2027-02-09", "CLOSED_HOLIDAY", "韩国春节假期（预计）", "Seollal Holiday (Provisional)", provisional=True),
        _single_override("2027-03-01", "CLOSED_HOLIDAY", "三一节（预计）", "Independence Movement Day (Provisional)", provisional=True),
        _single_override("2027-05-03", "CLOSED_HOLIDAY", "劳动节补休（预计）", "Labour Day Observed (Provisional)", provisional=True),
        _single_override("2027-05-05", "CLOSED_HOLIDAY", "儿童节（预计）", "Children's Day (Provisional)", provisional=True),
        _single_override("2027-05-13", "CLOSED_HOLIDAY", "佛诞日（预计）", "Buddha's Birthday (Provisional)", provisional=True),
        _single_override("2027-08-16", "CLOSED_HOLIDAY", "光复节补休（预计）", "Liberation Day Observed (Provisional)", provisional=True),
        _single_override("2027-09-14", "CLOSED_HOLIDAY", "中秋节假期（预计）", "Chuseok Holiday (Provisional)", provisional=True),
        _single_override("2027-09-15", "CLOSED_HOLIDAY", "中秋节（预计）", "Chuseok (Provisional)", provisional=True),
        _single_override("2027-09-16", "CLOSED_HOLIDAY", "中秋节假期（预计）", "Chuseok Holiday (Provisional)", provisional=True),
        _single_override("2027-10-04", "CLOSED_HOLIDAY", "开天节补休（预计）", "National Foundation Day Observed (Provisional)", provisional=True),
        _single_override("2027-10-11", "CLOSED_HOLIDAY", "韩文日补休（预计）", "Hangul Day Observed (Provisional)", provisional=True),
        _single_override("2027-11-18", "DELAYED_OPEN", "韩国高考日（CSAT）预计延后至 10:00 开盘、16:30 收盘", "Projected CSAT Exam Day (Delayed Open 10:00-16:30 KST, Provisional)", provisional=True, sessions=csat_sessions),
        _single_override("2027-12-27", "CLOSED_HOLIDAY", "圣诞节补休（预计）", "Christmas Day Observed (Provisional)", provisional=True),
        _single_override("2027-12-31", "CLOSED_HOLIDAY", "年末休市（预计）", "Year-End Market Holiday (Provisional)", provisional=True),
    ]

    return {
        "schemaVersion": SCHEMA_VERSION,
        "marketId": "XKRX",
        "displayNameZh": "韩股（KRX）",
        "displayNameEn": "Korea Equities (KRX)",
        "shortCode": "韩股",
        "timezone": "Asia/Seoul",
        "currency": "KRW",
        "calendarVersion": CALENDAR_VERSION,
        "coverageStart": COVERAGE_START,
        "coverageEnd": COVERAGE_END,
        "verifiedUntil": VERIFIED_UNTIL,
        "source": "2026年依据韩国交易所（KRX）官方休市与高考日特殊交易时间公告核实；2027年按韩国法定节假日及每年11月第三个周四高考日惯例推算并标记 provisional=true。",
        "notes": "韩股常规盘 09:00-15:30 连续交易，无午间休市；每年韩国大学修学能力考试日（CSAT）延后 1 小时至 10:00 开盘、16:30 收盘；每年最后一个工作日（12月31日）交易所休市。",
        "defaultWeekdays": list(DEFAULT_WEEKDAYS),
        "defaultSessions": [
            _session("REGULAR", "09:00", "15:30"),
        ],
        "dailyOverrides": _normalize_overrides(overrides),
        "defaultIndices": [
            "XKRX:INDEX:KS11",
            "XKRX:INDEX:KQ11",
        ],
    }


BUILDERS = {
    "XSHG": _build_xshg,
    "XHKG": _build_xhkg,
    "XNAS": _build_xnas,
    "XTKS": _build_xtks,
    "XKRX": _build_xkrx,
}


def build_all_calendars() -> dict[str, dict[str, Any]]:
    """Build all 5 exchange calendar payloads with computed SHA-256 digests."""
    calendars: dict[str, dict[str, Any]] = {}
    for market_id, builder in BUILDERS.items():
        payload = builder()
        payload["sha256"] = compute_sha256(payload)
        calendars[market_id] = payload
    return calendars


def write_calendars(output_dirs: list[Path]) -> list[Path]:
    """Generate and write identical JSON files into every target directory."""
    calendars = build_all_calendars()
    written_paths: list[Path] = []
    for out_dir in output_dirs:
        out_dir.mkdir(parents=True, exist_ok=True)
    for market_id, payload in calendars.items():
        serialized = json.dumps(payload, indent=2, ensure_ascii=False) + "\n"
        encoded = serialized.encode("utf-8")
        for out_dir in output_dirs:
            target = out_dir / f"{market_id}.json"
            target.write_bytes(encoded)
            written_paths.append(target)
    return written_paths


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Generate MarketWrist exchange calendar JSON files."
    )
    parser.add_argument(
        "--output-dir",
        action="append",
        type=Path,
        dest="output_dirs",
        help="Override target directory (can be passed multiple times). Defaults to Resources/Calendars and Packages/MarketCore/Sources/MarketCore/Resources/Calendars.",
    )
    args = parser.parse_args(argv)
    target_dirs = (
        args.output_dirs
        if args.output_dirs
        else [PRIMARY_OUTPUT_DIR, PACKAGE_OUTPUT_DIR]
    )
    written = write_calendars(target_dirs)
    print(f"Generated {len(BUILDERS)} market calendars across {len(target_dirs)} directories ({len(written)} files).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
