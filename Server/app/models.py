"""Pydantic v2 models matching API v1 and Swift MarketCore Codable schemas."""

from __future__ import annotations

import datetime as dt
import re
from enum import Enum
from typing import Any

from pydantic import BaseModel, ConfigDict, Field, field_validator

INSTRUMENT_ID_RE = re.compile(r"^[A-Z0-9]{3,10}:(STOCK|INDEX|ETF|FUTURE|FX|CRYPTO):[A-Z0-9._^-]{1,32}$")
LOCAL_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
LOCAL_TIME_RE = re.compile(r"^(?:[01]\d|2[0-3]):[0-5]\d$|^24:00$")


class MarketID(str, Enum):
    XSHG = "XSHG"
    XHKG = "XHKG"
    XNAS = "XNAS"
    XTKS = "XTKS"
    XKRX = "XKRX"


class MarketStatus(str, Enum):
    CLOSED_WEEKEND = "CLOSED_WEEKEND"
    CLOSED_HOLIDAY = "CLOSED_HOLIDAY"
    CLOSED_OTHER = "CLOSED_OTHER"
    PRE_MARKET = "PRE_MARKET"
    OPENING_AUCTION = "OPENING_AUCTION"
    REGULAR_AM = "REGULAR_AM"
    LUNCH_BREAK = "LUNCH_BREAK"
    REGULAR_PM = "REGULAR_PM"
    REGULAR = "REGULAR"
    CLOSING_AUCTION = "CLOSING_AUCTION"
    AFTER_HOURS = "AFTER_HOURS"
    OVERNIGHT = "OVERNIGHT"
    CLOSED = "CLOSED"
    UNKNOWN = "UNKNOWN"


class SessionType(str, Enum):
    PRE_MARKET = "PRE_MARKET"
    OPENING_AUCTION = "OPENING_AUCTION"
    REGULAR_AM = "REGULAR_AM"
    LUNCH_BREAK = "LUNCH_BREAK"
    REGULAR_PM = "REGULAR_PM"
    REGULAR = "REGULAR"
    CLOSING_AUCTION = "CLOSING_AUCTION"
    AFTER_HOURS = "AFTER_HOURS"
    OVERNIGHT = "OVERNIGHT"
    UNKNOWN = "UNKNOWN"

    @property
    def is_regular_session(self) -> bool:
        return self in {SessionType.REGULAR_AM, SessionType.REGULAR_PM, SessionType.REGULAR}

    @property
    def market_status(self) -> MarketStatus:
        return MarketStatus(self.value)


class OverrideKind(str, Enum):
    CLOSED_HOLIDAY = "CLOSED_HOLIDAY"
    EARLY_CLOSE = "EARLY_CLOSE"
    DELAYED_OPEN = "DELAYED_OPEN"
    ADJUSTED_WEEKEND_CLOSED = "ADJUSTED_WEEKEND_CLOSED"
    CLOSED_OTHER = "CLOSED_OTHER"
    SPECIAL_SESSION = "SPECIAL_SESSION"
    UNKNOWN = "UNKNOWN"

    @property
    def is_closed_day(self) -> bool:
        return self in {
            OverrideKind.CLOSED_HOLIDAY,
            OverrideKind.ADJUSTED_WEEKEND_CLOSED,
            OverrideKind.CLOSED_OTHER,
        }


class InstrumentType(str, Enum):
    STOCK = "STOCK"
    INDEX = "INDEX"
    ETF = "ETF"
    FUTURE = "FUTURE"
    FX = "FX"
    CRYPTO = "CRYPTO"


class QuoteQuality(str, Enum):
    REALTIME = "REALTIME"
    DELAYED = "DELAYED"
    EOD = "EOD"
    STALE = "STALE"
    UNAVAILABLE = "UNAVAILABLE"
    DEMO_PREVIEW = "DEMO_PREVIEW"


class ColorConvention(str, Enum):
    CHINA_RED_UP = "CHINA_RED_UP"
    INTERNATIONAL_GREEN_UP = "INTERNATIONAL_GREEN_UP"


class TimezoneDisplayMode(str, Enum):
    BEIJING = "BEIJING"
    DEVICE = "DEVICE"
    EXCHANGE = "EXCHANGE"


class ProviderMode(str, Enum):
    CLOCK_ONLY = "CLOCK_ONLY"
    DEMO_PREVIEW = "DEMO_PREVIEW"
    SERVER_BRIDGE = "SERVER_BRIDGE"
    TWELVE_DATA = "TWELVE_DATA"
    FINNHUB = "FINNHUB"


class ChangeDisplayFormat(str, Enum):
    PERCENT = "PERCENT"
    AMOUNT = "AMOUNT"
    BOTH = "BOTH"


class ComplicationStyle(str, Enum):
    RING_STOCKS = "RING_STOCKS"
    SPLIT_CLOCK_STOCKS = "SPLIT_CLOCK_STOCKS"
    TIMELINE_BAR = "TIMELINE_BAR"
    CLASSIC_COMPACT = "CLASSIC_COMPACT"


class APIModel(BaseModel):
    """Base model with standard JSON serialization options."""

    model_config = ConfigDict(populate_by_name=True, use_enum_values=False)


class ErrorResponse(APIModel):
    """Standard API v1 error payload matching Swift APIErrorPayload."""

    code: str
    message: str
    retryAfter: float | None = None
    requestId: str
    currentRevision: int | None = None
    currentETag: str | None = None


class HealthResponse(APIModel):
    """Public liveness response containing zero credentials or filesystem paths."""

    status: str = "ok"
    version: str = "1.0.0"
    providerMode: str
    calendarsLoaded: int


class SessionTemplate(APIModel):
    type: SessionType
    startLocal: str
    endLocal: str
    crossesMidnight: bool = False
    randomCloseEarliestLocal: str | None = None
    randomCloseLatestLocal: str | None = None


class DailyOverride(APIModel):
    date: str
    kind: OverrideKind
    reasonZh: str
    reasonEn: str
    provisional: bool = False
    sessions: list[SessionTemplate] = Field(default_factory=list)


class Calendar(APIModel):
    """Complete MarketCalendarFile schema (schemaVersion 1)."""

    schemaVersion: int
    marketId: MarketID
    displayNameZh: str
    displayNameEn: str
    shortCode: str
    timezone: str
    currency: str
    calendarVersion: str
    coverageStart: str
    coverageEnd: str
    verifiedUntil: str
    source: str
    notes: str
    defaultWeekdays: list[int]
    defaultSessions: list[SessionTemplate]
    dailyOverrides: list[DailyOverride]
    defaultIndices: list[str]
    sha256: str


class RandomCloseWindow(APIModel):
    earliestEnd: dt.datetime
    latestEnd: dt.datetime


class ResolvedSession(APIModel):
    id: str
    type: SessionType
    tradeDate: str
    start: dt.datetime
    end: dt.datetime
    randomCloseWindow: RandomCloseWindow | None = None


class MarketEvaluation(APIModel):
    """Point-in-time market schedule evaluation matching Swift MarketEvaluation."""

    marketId: MarketID
    displayNameZh: str
    displayNameEn: str
    shortCode: str
    timezoneIdentifier: str
    currency: str
    calendarVersion: str
    evaluatedAt: dt.datetime
    status: MarketStatus
    currentSession: ResolvedSession | None = None
    nextSession: ResolvedSession | None = None
    nextRegularOpen: dt.datetime | None = None
    currentPhaseEnd: dt.datetime | None = None
    finalRegularClose: dt.datetime | None = None
    daySessions: list[ResolvedSession] = Field(default_factory=list)
    tradeDate: str
    earlyClose: bool = False
    specialSchedule: bool = False
    specialReason: str | None = None
    calendarStale: bool = False
    calendarExpiringSoon: bool = False
    coverageEnd: str
    venueStatus: str = "SCHEDULED"
    phaseProgress: float | None = None
    nextHolidayOrSpecial: DailyOverride | None = None


class MarketsResponse(APIModel):
    evaluatedAt: dt.datetime
    markets: list[MarketEvaluation]


class Instrument(APIModel):
    """Instrument catalog entry matching Swift InstrumentMetadata."""

    id: str
    venueMIC: str
    type: InstrumentType
    symbol: str
    displayNameZh: str
    displayNameEn: str
    marketId: MarketID
    currency: str
    isIndex: bool
    defaultProviderSymbols: dict[str, str] = Field(default_factory=dict)


class InstrumentsResponse(APIModel):
    count: int
    instruments: list[Instrument]


class QuoteBatchRequest(APIModel):
    instruments: list[str]

    @field_validator("instruments")
    @classmethod
    def _normalize_ids(cls, values: list[str]) -> list[str]:
        return [v.strip().upper() for v in values]


class QuoteSnapshot(APIModel):
    """Sanitized quote snapshot strictly matching Swift QuoteSnapshot."""

    instrumentID: str
    displayName: str
    price: float
    currency: str
    previousRegularClose: float | None = None
    change: float | None = None
    changePercent: float | None = None
    extendedPrice: float | None = None
    extendedChange: float | None = None
    extendedChangePercent: float | None = None
    extendedBasisLabel: str | None = None
    session: SessionType = SessionType.UNKNOWN
    sourceTimestamp: dt.datetime
    receivedAt: dt.datetime
    provider: str
    quality: QuoteQuality
    delaySeconds: int | None = None
    dayHigh: float | None = None
    dayLow: float | None = None
    volume: float | None = None


class QuoteBatchResponse(APIModel):
    quotes: list[QuoteSnapshot]
    providerMode: str
    evaluatedAt: dt.datetime
    message: str | None = None


class WidgetMarketSummary(APIModel):
    marketId: MarketID
    shortCode: str
    status: MarketStatus
    tradeDate: str
    currentPhaseEnd: dt.datetime | None = None
    nextRegularOpen: dt.datetime | None = None
    earlyClose: bool = False
    calendarStale: bool = False


class WidgetQuoteSummary(APIModel):
    instrumentID: str
    displayName: str
    price: float
    currency: str
    changePercent: float | None = None
    quality: QuoteQuality
    sourceTimestamp: dt.datetime
    delaySeconds: int | None = None


class WidgetSnapshotResponse(APIModel):
    generatedAt: dt.datetime
    providerMode: str
    markets: list[WidgetMarketSummary]
    quotes: list[WidgetQuoteSummary]


class IntradayPoint(APIModel):
    timestamp: dt.datetime
    price: float


class HistorySeries(APIModel):
    """Intraday series matching Swift IntradaySeries / ServerHistoryResponse."""

    instrumentID: str
    currency: str
    previousRegularClose: float | None = None
    points: list[IntradayPoint] = Field(default_factory=list)
    provider: str
    quality: QuoteQuality
    delaySeconds: int | None = None
    sampledAt: dt.datetime
    range: str = "1d"
    note: str | None = None


class WatchlistGroup(APIModel):
    id: str
    name: str
    instrumentIDs: list[str] = Field(default_factory=list)
    marketFilter: MarketID | None = None


class ReminderRule(APIModel):
    id: str
    marketId: MarketID
    minutesBeforeOpen: int | None = None
    notifyOnOpen: bool = False
    notifyOnClose: bool = False
    enabled: bool = True

    @field_validator("minutesBeforeOpen")
    @classmethod
    def _clamp_minutes(cls, value: int | None) -> int | None:
        if value is None:
            return None
        return max(1, min(180, value))


class UserConfig(APIModel):
    """User configuration matching Swift MarketCore UserConfig."""

    schemaVersion: int = 1
    revision: int = 1
    originDevice: str = "server"
    updatedAt: dt.datetime = Field(default_factory=lambda: dt.datetime.now(dt.timezone.utc))
    selectedMarkets: list[MarketID] = Field(
        default_factory=lambda: [
            MarketID.XSHG,
            MarketID.XHKG,
            MarketID.XNAS,
            MarketID.XTKS,
            MarketID.XKRX,
        ]
    )
    pinnedMarket: MarketID | None = None
    watchlist: list[str] = Field(
        default_factory=lambda: [
            "XNAS:STOCK:AAPL",
            "XNAS:STOCK:MSFT",
            "XNAS:STOCK:NVDA",
            "XHKG:STOCK:0700.HK",
            "XHKG:STOCK:9988.HK",
            "XSHG:STOCK:600519",
            "XSHE:STOCK:000001",
            "XTKS:STOCK:7203.T",
            "XKRX:STOCK:005930.KS",
        ]
    )
    watchlistGroups: list[WatchlistGroup] = Field(default_factory=list)
    indexList: list[str] = Field(
        default_factory=lambda: [
            "XSHG:INDEX:000001",
            "XSHE:INDEX:399001",
            "XSHE:INDEX:399006",
            "XSHG:INDEX:000300",
            "XHKG:INDEX:HSI",
            "XHKG:INDEX:HSTECH",
            "XHKG:INDEX:HSCEI",
            "XNAS:INDEX:SPX",
            "XNAS:INDEX:IXIC",
            "XNAS:INDEX:NDX",
            "XNYS:INDEX:DJI",
            "XTKS:INDEX:N225",
            "XTKS:INDEX:TOPIX",
            "XKRX:INDEX:KS11",
            "XKRX:INDEX:KQ11",
        ]
    )
    displayTimezone: TimezoneDisplayMode = TimezoneDisplayMode.BEIJING
    colorConvention: ColorConvention = ColorConvention.CHINA_RED_UP
    showPrice: bool = True
    showSeconds: bool = False
    compactWatchLayout: bool = False
    remindersEnabled: bool = False
    reminderRules: list[ReminderRule] = Field(default_factory=list)
    providerMode: ProviderMode = ProviderMode.CLOCK_ONLY
    serverBaseURL: str | None = None
    lowDataModeAware: bool = True
    usIncludeOvernight: bool = True
    complicationMarket: MarketID = MarketID.XNAS
    complicationStockCount: int = 2
    complicationStocks: list[str] = Field(
        default_factory=lambda: [
            "XNAS:STOCK:AAPL",
            "XNAS:STOCK:NVDA",
        ]
    )
    complicationChangeFormat: ChangeDisplayFormat = ChangeDisplayFormat.PERCENT
    complicationShowExchangeTime: bool = True
    complicationStyle: ComplicationStyle = ComplicationStyle.RING_STOCKS

    @field_validator("revision")
    @classmethod
    def _min_revision(cls, value: int) -> int:
        return max(1, value)

    @field_validator("complicationStockCount")
    @classmethod
    def _clamp_complication_stock_count(cls, value: int) -> int:
        return max(0, min(2, value))

    @field_validator("watchlist", "indexList", "complicationStocks")
    @classmethod
    def _validate_instrument_lists(cls, items: list[str]) -> list[str]:
        seen: set[str] = set()
        normalized: list[str] = []
        for raw in items:
            item = raw.strip().upper()
            if not INSTRUMENT_ID_RE.match(item):
                raise ValueError(f"Invalid InstrumentID format: {raw!r}")
            if item not in seen:
                seen.add(item)
                normalized.append(item)
        return normalized


class EconomicEvent(APIModel):
    """Static auditable economic calendar framework metadata (no predictions)."""

    id: str
    titleZh: str
    titleEn: str
    marketId: MarketID
    countryOrRegion: str
    scheduledLocalTime: str
    timezone: str
    scheduledAtUtc: dt.datetime
    source: str
    sourceUrl: str
    impactLevel: str
    isExampleStatic: bool = True
    disclaimer: str


class EconomicEventsResponse(APIModel):
    schemaVersion: int = 1
    disclaimer: str
    events: list[EconomicEvent]


class AppError(Exception):
    """Structured API v1 application error rendered uniformly by FastAPI handler."""

    def __init__(
        self,
        status_code: int,
        code: str,
        message: str,
        *,
        retry_after: float | None = None,
        headers: dict[str, str] | None = None,
        current_revision: int | None = None,
        current_etag: str | None = None,
    ) -> None:
        super().__init__(message)
        self.status_code = status_code
        self.code = code
        self.message = message
        self.retry_after = retry_after
        self.headers = headers or {}
        self.current_revision = current_revision
        self.current_etag = current_etag
