"""Exchange trading calendar loading, SHA-256 verification, and ZoneInfo evaluation."""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import re
import zoneinfo
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .models import (
    AppError,
    Calendar,
    DailyOverride,
    MarketEvaluation,
    MarketID,
    MarketStatus,
    OverrideKind,
    RandomCloseWindow,
    ResolvedSession,
    SessionTemplate,
    SessionType,
)

_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
_TIME_RE = re.compile(r"^(?:[01]\d|2[0-3]):[0-5]\d$|^24:00$")
_MARKET_DEFAULT_ORDER: dict[MarketID, int] = {
    MarketID.XSHG: 0,
    MarketID.XHKG: 1,
    MarketID.XNAS: 2,
    MarketID.XTKS: 3,
    MarketID.XKRX: 4,
}


def compute_canonical_sha256(payload: dict[str, Any]) -> str:
    """Compute canonical SHA-256 hex digest ignoring the 'sha256' key."""
    without_sha = {k: v for k, v in payload.items() if k != "sha256"}
    canonical = json.dumps(
        without_sha,
        sort_keys=True,
        ensure_ascii=False,
        separators=(",", ":"),
    ).encode("utf-8")
    return hashlib.sha256(canonical).hexdigest()


def parse_local_date(value: str) -> dt.date:
    if not _DATE_RE.match(value):
        raise ValueError(f"Invalid YYYY-MM-DD date: {value!r}")
    return dt.date.fromisoformat(value)


def _parse_hhmm(value: str) -> tuple[int, int]:
    if not _TIME_RE.match(value):
        raise ValueError(f"Invalid HH:mm time: {value!r}")
    hour_s, min_s = value.split(":")
    return int(hour_s), int(min_s)


def _make_zoned_utc(local_date: dt.date, hour: int, minute: int, tz: zoneinfo.ZoneInfo) -> dt.datetime:
    if hour == 24 and minute == 0:
        target = local_date + dt.timedelta(days=1)
        local_dt = dt.datetime(target.year, target.month, target.day, 0, 0, tzinfo=tz)
    else:
        local_dt = dt.datetime(local_date.year, local_date.month, local_date.day, hour, minute, tzinfo=tz)
    return local_dt.astimezone(dt.timezone.utc)


def _validate_session_templates(templates: list[SessionTemplate], context: str) -> None:
    if not templates:
        raise ValueError(f"{context} must not be empty")
    last_end = -1
    first_start: int | None = None
    for idx, sess in enumerate(templates):
        if sess.type == SessionType.UNKNOWN:
            raise ValueError(f"{context}[{idx}] has UNKNOWN session type")
        sh, sm = _parse_hhmm(sess.startLocal)
        eh, em = _parse_hhmm(sess.endLocal)
        start_min = sh * 60 + sm
        end_min = eh * 60 + em
        if sess.crossesMidnight or end_min <= start_min:
            end_min += 24 * 60
        if end_min <= start_min or end_min - start_min > 24 * 60:
            raise ValueError(f"{context}[{idx}] invalid span {sess.startLocal}-{sess.endLocal}")
        if first_start is None:
            first_start = start_min
        if start_min < last_end:
            raise ValueError(f"{context}[{idx}] overlaps or is out of order")
        last_end = end_min

        if (sess.randomCloseEarliestLocal is None) != (sess.randomCloseLatestLocal is None):
            raise ValueError(f"{context}[{idx}] incomplete randomClose window")
        if sess.randomCloseEarliestLocal is not None and sess.randomCloseLatestLocal is not None:
            eh_r, em_r = _parse_hhmm(sess.randomCloseEarliestLocal)
            lh_r, lm_r = _parse_hhmm(sess.randomCloseLatestLocal)
            e_min = eh_r * 60 + em_r
            l_min = lh_r * 60 + lm_r
            if e_min < start_min:
                e_min += 24 * 60
            if l_min < start_min:
                l_min += 24 * 60
            if not (start_min <= e_min <= l_min <= end_min):
                raise ValueError(f"{context}[{idx}] randomClose window out of bounds")

    if first_start is not None and last_end - first_start > 24 * 60:
        raise ValueError(f"{context} total daily span exceeds 24 hours")


def validate_loaded_calendar(raw_payload: dict[str, Any]) -> Calendar:
    """Validate calendar JSON schema, ZoneInfo, sessions, overrides, and SHA-256."""
    cal = Calendar.model_validate(raw_payload)
    if cal.schemaVersion != 1:
        raise ValueError(f"Unsupported schemaVersion: {cal.schemaVersion}")

    # Verify IANA timezone resolves cleanly with ZoneInfo + tzdata.
    zoneinfo.ZoneInfo(cal.timezone)

    cov_start = parse_local_date(cal.coverageStart)
    cov_end = parse_local_date(cal.coverageEnd)
    parse_local_date(cal.verifiedUntil)
    if cov_end < cov_start:
        raise ValueError(f"coverageEnd {cov_end} < coverageStart {cov_start}")

    if not cal.defaultWeekdays or any(not (1 <= d <= 7) for d in cal.defaultWeekdays):
        raise ValueError(f"Invalid defaultWeekdays: {cal.defaultWeekdays}")

    _validate_session_templates(cal.defaultSessions, f"{cal.marketId.value}.defaultSessions")

    prev_date: dt.date | None = None
    for override in cal.dailyOverrides:
        o_date = parse_local_date(override.date)
        if prev_date is not None and o_date <= prev_date:
            raise ValueError(f"{cal.marketId.value} unsorted/duplicate override {override.date}")
        prev_date = o_date
        if override.kind.is_closed_day:
            if override.sessions:
                raise ValueError(f"{cal.marketId.value} closed override {override.date} must have empty sessions")
        else:
            _validate_session_templates(override.sessions, f"{cal.marketId.value}.override[{override.date}]")

    expected_sha = compute_canonical_sha256(raw_payload)
    if cal.sha256.lower() != expected_sha:
        raise ValueError(
            f"{cal.marketId.value} sha256 mismatch: file={cal.sha256}, computed={expected_sha}"
        )

    return cal


@dataclass(frozen=True, slots=True)
class _ResolvedDay:
    date_str: str
    sessions: list[ResolvedSession]
    closed_kind: OverrideKind | None
    early_close: bool
    special_schedule: bool
    special_reason: str | None


def _resolve_day(
    target_date: dt.date,
    calendar: Calendar,
    overrides_by_date: dict[str, DailyOverride],
    tz: zoneinfo.ZoneInfo,
    *,
    include_overnight: bool = False,
) -> _ResolvedDay:
    date_str = target_date.isoformat()
    iso_weekday = target_date.isoweekday()
    override = overrides_by_date.get(date_str)

    if override is not None:
        if override.kind.is_closed_day:
            templates: list[SessionTemplate] = []
            closed_kind: OverrideKind | None = override.kind
            early_close = False
        else:
            templates = override.sessions
            closed_kind = None
            early_close = override.kind == OverrideKind.EARLY_CLOSE
        special_schedule = True
        special_reason: str | None = override.reasonZh
    elif iso_weekday in calendar.defaultWeekdays:
        templates = calendar.defaultSessions
        closed_kind = None
        early_close = False
        special_schedule = False
        special_reason = None
    else:
        templates = []
        closed_kind = None
        early_close = False
        special_schedule = False
        special_reason = None

    resolved_sessions: list[ResolvedSession] = []
    for tmpl in templates:
        sh, sm = _parse_hhmm(tmpl.startLocal)
        eh, em = _parse_hhmm(tmpl.endLocal)
        start_dt = _make_zoned_utc(target_date, sh, sm, tz)

        start_min = sh * 60 + sm
        end_min = eh * 60 + em
        crosses = tmpl.crossesMidnight or (end_min <= start_min)

        if eh == 24 and em == 0:
            end_dt = _make_zoned_utc(target_date + dt.timedelta(days=1), 0, 0, tz)
        elif crosses:
            end_dt = _make_zoned_utc(target_date + dt.timedelta(days=1), eh, em, tz)
        else:
            end_dt = _make_zoned_utc(target_date, eh, em, tz)

        if end_dt <= start_dt:
            continue

        random_window: RandomCloseWindow | None = None
        if tmpl.randomCloseEarliestLocal and tmpl.randomCloseLatestLocal:
            er_h, er_m = _parse_hhmm(tmpl.randomCloseEarliestLocal)
            lt_h, lt_m = _parse_hhmm(tmpl.randomCloseLatestLocal)
            e_date = target_date + dt.timedelta(days=1) if (er_h * 60 + er_m) < start_min else target_date
            l_date = target_date + dt.timedelta(days=1) if (lt_h * 60 + lt_m) < start_min else target_date
            random_window = RandomCloseWindow(
                earliestEnd=_make_zoned_utc(e_date, er_h, er_m, tz),
                latestEnd=_make_zoned_utc(l_date, lt_h, lt_m, tz),
            )

        resolved_sessions.append(
            ResolvedSession(
                id=f"{calendar.marketId.value}:{date_str}:{tmpl.type.value}:{tmpl.startLocal}",
                type=tmpl.type,
                tradeDate=date_str,
                start=start_dt,
                end=end_dt,
                randomCloseWindow=random_window,
            )
        )

    if include_overnight and calendar.marketId == MarketID.XNAS:
        pre_market = next((s for s in resolved_sessions if s.type == SessionType.PRE_MARKET), None)
        if pre_market is not None:
            overnight_start = _make_zoned_utc(target_date - dt.timedelta(days=1), 21, 0, tz)
            if pre_market.start > overnight_start:
                resolved_sessions.insert(
                    0,
                    ResolvedSession(
                        id=f"{calendar.marketId.value}:{date_str}:{SessionType.OVERNIGHT.value}:21:00",
                        type=SessionType.OVERNIGHT,
                        tradeDate=date_str,
                        start=overnight_start,
                        end=pre_market.start,
                        randomCloseWindow=None,
                    ),
                )

    return _ResolvedDay(
        date_str=date_str,
        sessions=resolved_sessions,
        closed_kind=closed_kind,
        early_close=early_close,
        special_schedule=special_schedule,
        special_reason=special_reason,
    )


def _find_first_future_session(
    after_local_date: dt.date,
    evaluated_at: dt.datetime,
    coverage_end: dt.date,
    calendar: Calendar,
    overrides_by_date: dict[str, DailyOverride],
    tz: zoneinfo.ZoneInfo,
    *,
    regular_only: bool,
    include_overnight: bool = False,
) -> ResolvedSession | None:
    for offset in range(1, 1001):
        candidate_date = after_local_date + dt.timedelta(days=offset)
        if candidate_date > coverage_end:
            break
        schedule = _resolve_day(
            candidate_date,
            calendar,
            overrides_by_date,
            tz,
            include_overnight=include_overnight,
        )
        for sess in schedule.sessions:
            if sess.start > evaluated_at and (not regular_only or sess.type.is_regular_session):
                return sess
    return None


def _session_progress(session: ResolvedSession, at_dt: dt.datetime) -> float | None:
    total = (session.end - session.start).total_seconds()
    if total <= 0 or not (session.start <= at_dt < session.end):
        return None
    elapsed = (at_dt - session.start).total_seconds()
    return max(0.0, min(1.0, elapsed / total))


def _stale_evaluation(
    calendar: Calendar,
    evaluated_at: dt.datetime,
    trade_date: str,
    reason: str,
) -> MarketEvaluation:
    return MarketEvaluation(
        marketId=calendar.marketId,
        displayNameZh=calendar.displayNameZh,
        displayNameEn=calendar.displayNameEn,
        shortCode=calendar.shortCode,
        timezoneIdentifier=calendar.timezone,
        currency=calendar.currency,
        calendarVersion=calendar.calendarVersion,
        evaluatedAt=evaluated_at,
        status=MarketStatus.UNKNOWN,
        currentSession=None,
        nextSession=None,
        nextRegularOpen=None,
        currentPhaseEnd=None,
        finalRegularClose=None,
        daySessions=[],
        tradeDate=trade_date,
        earlyClose=False,
        specialSchedule=False,
        specialReason=reason,
        calendarStale=True,
        calendarExpiringSoon=True,
        coverageEnd=calendar.coverageEnd,
        venueStatus="CALENDAR_STALE",
        phaseProgress=None,
        nextHolidayOrSpecial=None,
    )


def evaluate_market(
    calendar: Calendar,
    evaluated_at: dt.datetime | None = None,
    *,
    include_overnight: bool = False,
) -> MarketEvaluation:
    """Evaluate point-in-time market status matching Swift SessionEngine logic."""
    now_utc = (
        evaluated_at.astimezone(dt.timezone.utc)
        if evaluated_at is not None and evaluated_at.tzinfo is not None
        else (
            evaluated_at.replace(tzinfo=dt.timezone.utc)
            if evaluated_at is not None
            else dt.datetime.now(dt.timezone.utc)
        )
    )
    tz = zoneinfo.ZoneInfo(calendar.timezone)
    local_dt = now_utc.astimezone(tz)
    local_date = local_dt.date()
    local_date_str = local_date.isoformat()

    cov_start_date = parse_local_date(calendar.coverageStart)
    cov_end_date = parse_local_date(calendar.coverageEnd)
    cov_start_utc = _make_zoned_utc(cov_start_date, 0, 0, tz)
    cov_end_excl_utc = _make_zoned_utc(cov_end_date + dt.timedelta(days=1), 0, 0, tz)

    if now_utc < cov_start_utc or now_utc >= cov_end_excl_utc:
        return _stale_evaluation(
            calendar=calendar,
            evaluated_at=now_utc,
            trade_date=local_date_str,
            reason=f"日历已超出覆盖范围（至 {calendar.coverageEnd}），请更新日历",
        )

    expiring_soon = (cov_end_date - local_date).days <= 14
    overrides_by_date = {o.date: o for o in calendar.dailyOverrides}
    next_holiday_or_special = next(
        (
            o
            for o in calendar.dailyOverrides
            if o.date >= local_date_str and o.kind != OverrideKind.ADJUSTED_WEEKEND_CLOSED
        ),
        None,
    ) or next((o for o in calendar.dailyOverrides if o.date >= local_date_str), None)

    # Scan [localDate - 1, localDate, localDate + 1, localDate + 2] for active cross-midnight or overnight sessions.
    candidate_dates = [
        local_date - dt.timedelta(days=1),
        local_date,
        local_date + dt.timedelta(days=1),
        local_date + dt.timedelta(days=2),
    ]
    candidate_schedules = [
        _resolve_day(d, calendar, overrides_by_date, tz, include_overnight=include_overnight)
        for d in candidate_dates
    ]

    active_pair: tuple[_ResolvedDay, ResolvedSession] | None = None
    for schedule in candidate_schedules:
        for sess in schedule.sessions:
            if sess.start <= now_utc < sess.end:
                active_pair = (schedule, sess)
                break
        if active_pair is not None:
            break

    if active_pair is not None:
        active_sched, active_sess = active_pair
        active_date = parse_local_date(active_sched.date_str)
        day_sessions = active_sched.sessions

        next_sess = next((s for s in day_sessions if s.start > now_utc), None)
        if next_sess is None:
            next_sess = _find_first_future_session(
                active_date,
                now_utc,
                cov_end_date,
                calendar,
                overrides_by_date,
                tz,
                regular_only=False,
                include_overnight=include_overnight,
            )

        next_reg_sess = next((s for s in day_sessions if s.type.is_regular_session and s.start > now_utc), None)
        if next_reg_sess is None:
            next_reg_sess = _find_first_future_session(
                active_date,
                now_utc,
                cov_end_date,
                calendar,
                overrides_by_date,
                tz,
                regular_only=True,
                include_overnight=include_overnight,
            )

        regular_sessions = [s for s in day_sessions if s.type.is_regular_session]
        final_regular_close = regular_sessions[-1].end if regular_sessions else None

        return MarketEvaluation(
            marketId=calendar.marketId,
            displayNameZh=calendar.displayNameZh,
            displayNameEn=calendar.displayNameEn,
            shortCode=calendar.shortCode,
            timezoneIdentifier=calendar.timezone,
            currency=calendar.currency,
            calendarVersion=calendar.calendarVersion,
            evaluatedAt=now_utc,
            status=active_sess.type.market_status,
            currentSession=active_sess,
            nextSession=next_sess,
            nextRegularOpen=next_reg_sess.start if next_reg_sess else None,
            currentPhaseEnd=active_sess.end,
            finalRegularClose=final_regular_close,
            daySessions=day_sessions,
            tradeDate=active_sched.date_str,
            earlyClose=active_sched.early_close,
            specialSchedule=active_sched.special_schedule,
            specialReason=active_sched.special_reason,
            calendarStale=False,
            calendarExpiringSoon=expiring_soon,
            coverageEnd=calendar.coverageEnd,
            venueStatus="SCHEDULED",
            phaseProgress=_session_progress(active_sess, now_utc),
            nextHolidayOrSpecial=next_holiday_or_special,
        )

    local_sched = candidate_schedules[1]
    day_sessions = local_sched.sessions
    regular_sessions = [s for s in day_sessions if s.type.is_regular_session]
    final_regular_close = regular_sessions[-1].end if regular_sessions else None

    if day_sessions:
        prev_today = next((s for s in reversed(day_sessions) if s.end <= now_utc), None)
        next_today = next((s for s in day_sessions if s.start > now_utc), None)

        if prev_today is not None and next_today is not None:
            gap_status = (
                MarketStatus.PRE_MARKET
                if prev_today.type == SessionType.OPENING_AUCTION and next_today.type.is_regular_session
                else MarketStatus.CLOSED
            )
            gap_total = (next_today.start - prev_today.end).total_seconds()
            gap_progress = (
                max(0.0, min(1.0, (now_utc - prev_today.end).total_seconds() / gap_total))
                if gap_total > 0
                else None
            )
            next_reg = next(
                (s.start for s in day_sessions if s.type.is_regular_session and s.start > now_utc),
                None,
            )
            if next_reg is None:
                future_reg = _find_first_future_session(
                    local_date, now_utc, cov_end_date, calendar, overrides_by_date, tz, regular_only=True
                )
                next_reg = future_reg.start if future_reg else None

            return MarketEvaluation(
                marketId=calendar.marketId,
                displayNameZh=calendar.displayNameZh,
                displayNameEn=calendar.displayNameEn,
                shortCode=calendar.shortCode,
                timezoneIdentifier=calendar.timezone,
                currency=calendar.currency,
                calendarVersion=calendar.calendarVersion,
                evaluatedAt=now_utc,
                status=gap_status,
                currentSession=None,
                nextSession=next_today,
                nextRegularOpen=next_reg,
                currentPhaseEnd=next_today.start,
                finalRegularClose=final_regular_close,
                daySessions=day_sessions,
                tradeDate=local_date_str,
                earlyClose=local_sched.early_close,
                specialSchedule=local_sched.special_schedule,
                specialReason=local_sched.special_reason,
                calendarStale=False,
                calendarExpiringSoon=expiring_soon,
                coverageEnd=calendar.coverageEnd,
                venueStatus="SCHEDULED",
                phaseProgress=gap_progress,
                nextHolidayOrSpecial=next_holiday_or_special,
            )

        if next_today is not None:
            next_reg = next(
                (s.start for s in day_sessions if s.type.is_regular_session and s.start > now_utc),
                None,
            )
            if next_reg is None:
                future_reg = _find_first_future_session(
                    local_date, now_utc, cov_end_date, calendar, overrides_by_date, tz, regular_only=True
                )
                next_reg = future_reg.start if future_reg else None

            return MarketEvaluation(
                marketId=calendar.marketId,
                displayNameZh=calendar.displayNameZh,
                displayNameEn=calendar.displayNameEn,
                shortCode=calendar.shortCode,
                timezoneIdentifier=calendar.timezone,
                currency=calendar.currency,
                calendarVersion=calendar.calendarVersion,
                evaluatedAt=now_utc,
                status=MarketStatus.CLOSED,
                currentSession=None,
                nextSession=next_today,
                nextRegularOpen=next_reg,
                currentPhaseEnd=None,
                finalRegularClose=final_regular_close,
                daySessions=day_sessions,
                tradeDate=local_date_str,
                earlyClose=local_sched.early_close,
                specialSchedule=local_sched.special_schedule,
                specialReason=local_sched.special_reason,
                calendarStale=False,
                calendarExpiringSoon=expiring_soon,
                coverageEnd=calendar.coverageEnd,
                venueStatus="SCHEDULED",
                phaseProgress=None,
                nextHolidayOrSpecial=next_holiday_or_special,
            )

        future_sess = _find_first_future_session(
            local_date,
            now_utc,
            cov_end_date,
            calendar,
            overrides_by_date,
            tz,
            regular_only=False,
            include_overnight=include_overnight,
        )
        future_reg = _find_first_future_session(
            local_date,
            now_utc,
            cov_end_date,
            calendar,
            overrides_by_date,
            tz,
            regular_only=True,
            include_overnight=include_overnight,
        )
        pause_end: dt.datetime | None = None
        pause_progress: float | None = None
        pause_reason = local_sched.special_reason
        if (
            calendar.marketId == MarketID.XNAS
            and day_sessions
            and future_sess is not None
            and future_sess.type == SessionType.OVERNIGHT
        ):
            prev_end = day_sessions[-1].end
            gap_sec = (future_sess.start - prev_end).total_seconds()
            if 0 < gap_sec <= 2 * 3600:
                pause_end = future_sess.start
                pause_progress = max(0.0, min(1.0, (now_utc - prev_end).total_seconds() / gap_sec))
                pause_reason = pause_reason or "美股 20:00–21:00 ET 例行暂停"
        return MarketEvaluation(
            marketId=calendar.marketId,
            displayNameZh=calendar.displayNameZh,
            displayNameEn=calendar.displayNameEn,
            shortCode=calendar.shortCode,
            timezoneIdentifier=calendar.timezone,
            currency=calendar.currency,
            calendarVersion=calendar.calendarVersion,
            evaluatedAt=now_utc,
            status=MarketStatus.CLOSED,
            currentSession=None,
            nextSession=future_sess,
            nextRegularOpen=future_reg.start if future_reg else None,
            currentPhaseEnd=pause_end,
            finalRegularClose=final_regular_close,
            daySessions=day_sessions,
            tradeDate=local_date_str,
            earlyClose=local_sched.early_close,
            specialSchedule=local_sched.special_schedule,
            specialReason=pause_reason,
            calendarStale=False,
            calendarExpiringSoon=expiring_soon,
            coverageEnd=calendar.coverageEnd,
            venueStatus="SCHEDULED",
            phaseProgress=pause_progress,
            nextHolidayOrSpecial=next_holiday_or_special,
        )

    # Closed day (weekend, holiday, or adjusted closed weekend).
    if local_sched.closed_kind == OverrideKind.CLOSED_HOLIDAY:
        closed_status = MarketStatus.CLOSED_HOLIDAY
    elif local_sched.closed_kind == OverrideKind.CLOSED_OTHER:
        closed_status = MarketStatus.CLOSED_OTHER
    else:
        closed_status = MarketStatus.CLOSED_WEEKEND

    future_sess = _find_first_future_session(
        local_date,
        now_utc,
        cov_end_date,
        calendar,
        overrides_by_date,
        tz,
        regular_only=False,
        include_overnight=include_overnight,
    )
    future_reg = _find_first_future_session(
        local_date,
        now_utc,
        cov_end_date,
        calendar,
        overrides_by_date,
        tz,
        regular_only=True,
        include_overnight=include_overnight,
    )
    return MarketEvaluation(
        marketId=calendar.marketId,
        displayNameZh=calendar.displayNameZh,
        displayNameEn=calendar.displayNameEn,
        shortCode=calendar.shortCode,
        timezoneIdentifier=calendar.timezone,
        currency=calendar.currency,
        calendarVersion=calendar.calendarVersion,
        evaluatedAt=now_utc,
        status=closed_status,
        currentSession=None,
        nextSession=future_sess,
        nextRegularOpen=future_reg.start if future_reg else None,
        currentPhaseEnd=None,
        finalRegularClose=None,
        daySessions=[],
        tradeDate=local_date_str,
        earlyClose=False,
        specialSchedule=local_sched.special_schedule,
        specialReason=local_sched.special_reason,
        calendarStale=False,
        calendarExpiringSoon=expiring_soon,
        coverageEnd=calendar.coverageEnd,
        venueStatus="SCHEDULED",
        phaseProgress=None,
        nextHolidayOrSpecial=next_holiday_or_special,
    )


def _eval_sort_key(ev: MarketEvaluation) -> tuple[Any, ...]:
    if ev.calendarStale or ev.status == MarketStatus.UNKNOWN:
        rank = 4
    elif ev.status in {MarketStatus.REGULAR_AM, MarketStatus.REGULAR_PM, MarketStatus.REGULAR}:
        rank = 0
    elif ev.status in {
        MarketStatus.PRE_MARKET,
        MarketStatus.OPENING_AUCTION,
        MarketStatus.CLOSING_AUCTION,
        MarketStatus.AFTER_HOURS,
        MarketStatus.OVERNIGHT,
    }:
        rank = 1
    elif ev.status == MarketStatus.LUNCH_BREAK:
        rank = 2
    else:
        rank = 3

    max_ts = dt.datetime.max.replace(tzinfo=dt.timezone.utc)
    active_end = ev.currentPhaseEnd if rank in (0, 1) and ev.currentPhaseEnd else max_ts
    next_open = ev.nextRegularOpen or (ev.nextSession.start if ev.nextSession else max_ts)
    return (rank, active_end, next_open, _MARKET_DEFAULT_ORDER.get(ev.marketId, 99))


class CalendarService:
    """Loads, verifies, caches, and evaluates all exchange calendars."""

    def __init__(self, calendars_dir: Path) -> None:
        self.calendars_dir = Path(calendars_dir)
        self._calendars: dict[MarketID, Calendar] = {}
        self._raw_payloads: dict[MarketID, dict[str, Any]] = {}
        self.reload()

    def reload(self) -> None:
        if not self.calendars_dir.is_dir():
            raise FileNotFoundError(f"Calendars directory not found: {self.calendars_dir}")

        loaded: dict[MarketID, Calendar] = {}
        raw_map: dict[MarketID, dict[str, Any]] = {}
        for path in sorted(self.calendars_dir.glob("*.json")):
            raw = json.loads(path.read_text(encoding="utf-8"))
            cal = validate_loaded_calendar(raw)
            loaded[cal.marketId] = cal
            raw_map[cal.marketId] = raw

        if not loaded:
            raise ValueError(f"No valid calendar JSON files found in {self.calendars_dir}")

        self._calendars = loaded
        self._raw_payloads = raw_map

    @property
    def count(self) -> int:
        return len(self._calendars)

    def get_calendar(self, market_id: MarketID) -> Calendar:
        cal = self._calendars.get(market_id)
        if cal is None:
            raise AppError(404, "CALENDAR_NOT_FOUND", f"Calendar not found for market {market_id.value}")
        return cal

    def resolve_market_id(self, raw_market: str) -> MarketID:
        normalized = raw_market.strip().upper()
        try:
            market_id = MarketID(normalized)
        except ValueError as exc:
            raise AppError(404, "MARKET_NOT_FOUND", f"Unknown market identifier: {raw_market}") from exc
        if market_id not in self._calendars:
            raise AppError(404, "MARKET_NOT_FOUND", f"Calendar not loaded for market: {raw_market}")
        return market_id

    def get_calendar_response(
        self,
        raw_market: str,
        *,
        from_date: str | None = None,
        to_date: str | None = None,
    ) -> tuple[dict[str, Any], str, str]:
        """Return (payload_dict, sha256_hex, etag) with optional dailyOverrides date filter."""
        market_id = self.resolve_market_id(raw_market)

        parsed_from: dt.date | None = None
        parsed_to: dt.date | None = None
        if from_date is not None:
            try:
                parsed_from = parse_local_date(from_date.strip())
            except ValueError as exc:
                raise AppError(400, "INVALID_DATE", f"Invalid 'from' date (expected YYYY-MM-DD): {from_date}") from exc
        if to_date is not None:
            try:
                parsed_to = parse_local_date(to_date.strip())
            except ValueError as exc:
                raise AppError(400, "INVALID_DATE", f"Invalid 'to' date (expected YYYY-MM-DD): {to_date}") from exc
        if parsed_from is not None and parsed_to is not None and parsed_from > parsed_to:
            raise AppError(400, "INVALID_DATE_RANGE", "'from' date must not exceed 'to' date")

        base_payload = self._raw_payloads[market_id]
        if parsed_from is None and parsed_to is None:
            sha_hex = str(base_payload["sha256"])
            return base_payload, sha_hex, f'"{sha_hex}"'

        from_str = parsed_from.isoformat() if parsed_from else None
        to_str = parsed_to.isoformat() if parsed_to else None
        filtered_overrides = [
            item
            for item in base_payload.get("dailyOverrides", [])
            if (from_str is None or item["date"] >= from_str)
            and (to_str is None or item["date"] <= to_str)
        ]
        filtered = dict(base_payload)
        filtered["dailyOverrides"] = filtered_overrides
        filtered_sha = compute_canonical_sha256(filtered)
        filtered["sha256"] = filtered_sha
        return filtered, filtered_sha, f'"{filtered_sha}"'

    def evaluate_single(
        self,
        market_id: MarketID,
        evaluated_at: dt.datetime | None = None,
        *,
        include_overnight: bool = False,
    ) -> MarketEvaluation:
        return evaluate_market(
            self.get_calendar(market_id),
            evaluated_at=evaluated_at,
            include_overnight=include_overnight,
        )

    def evaluate_all(
        self,
        evaluated_at: dt.datetime | None = None,
        market_ids: list[MarketID] | None = None,
        *,
        include_overnight: bool = False,
    ) -> list[MarketEvaluation]:
        now_utc = (
            evaluated_at.astimezone(dt.timezone.utc)
            if evaluated_at is not None and evaluated_at.tzinfo is not None
            else (
                evaluated_at.replace(tzinfo=dt.timezone.utc)
                if evaluated_at is not None
                else dt.datetime.now(dt.timezone.utc)
            )
        )
        targets = market_ids if market_ids is not None else list(_MARKET_DEFAULT_ORDER.keys())
        evaluations = [
            evaluate_market(
                self._calendars[m],
                evaluated_at=now_utc,
                include_overnight=include_overnight,
            )
            for m in targets
            if m in self._calendars
        ]
        evaluations.sort(key=_eval_sort_key)
        return evaluations
