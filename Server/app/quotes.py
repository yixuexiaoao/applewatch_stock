"""Instrument catalog, quote sanitization, and upstream provider adapters."""

from __future__ import annotations

import datetime as dt
import email.utils
import hashlib
import logging
import math
import time
from typing import Any

import httpx

from .calendars import CalendarService
from .config import Settings
from .models import (
    INSTRUMENT_ID_RE,
    AppError,
    HistorySeries,
    Instrument,
    InstrumentType,
    IntradayPoint,
    MarketEvaluation,
    MarketID,
    MarketStatus,
    QuoteBatchResponse,
    QuoteQuality,
    QuoteSnapshot,
    SessionType,
)
from .storage import SQLiteStorage

logger = logging.getLogger("marketwrist.quotes")

_VENUE_TO_MARKET: dict[str, tuple[MarketID, str]] = {
    "XSHG": (MarketID.XSHG, "CNY"),
    "XSHE": (MarketID.XSHG, "CNY"),
    "BJSE": (MarketID.XSHG, "CNY"),
    "XHKG": (MarketID.XHKG, "HKD"),
    "XNAS": (MarketID.XNAS, "USD"),
    "XNYS": (MarketID.XNAS, "USD"),
    "ARCX": (MarketID.XNAS, "USD"),
    "BATS": (MarketID.XNAS, "USD"),
    "IEXG": (MarketID.XNAS, "USD"),
    "XTKS": (MarketID.XTKS, "JPY"),
    "XJPX": (MarketID.XTKS, "JPY"),
    "XKRX": (MarketID.XKRX, "KRW"),
    "XKOS": (MarketID.XKRX, "KRW"),
}

_CLOSED_MARKET_STATUSES = {
    MarketStatus.CLOSED,
    MarketStatus.CLOSED_WEEKEND,
    MarketStatus.CLOSED_HOLIDAY,
    MarketStatus.CLOSED_OTHER,
}


def _inst(
    venue_mic: str,
    inst_type: InstrumentType,
    symbol: str,
    name_zh: str,
    name_en: str,
    market_id: MarketID,
    currency: str,
    is_index: bool,
    provider_symbols: dict[str, str],
) -> Instrument:
    inst_id = f"{venue_mic}:{inst_type.value}:{symbol}"
    return Instrument(
        id=inst_id,
        venueMIC=venue_mic,
        type=inst_type,
        symbol=symbol,
        displayNameZh=name_zh,
        displayNameEn=name_en,
        marketId=market_id,
        currency=currency,
        isIndex=is_index,
        defaultProviderSymbols=provider_symbols,
    )


DEFAULT_INSTRUMENTS: list[Instrument] = [
    # Default Indices (matching Swift DefaultCatalog)
    _inst("XSHG", InstrumentType.INDEX, "000001", "上证指数", "SSE Composite Index", MarketID.XSHG, "CNY", True, {"twelveData": "000001.SS", "finnhub": "000001.SS", "serverBridge": "XSHG:INDEX:000001"}),
    _inst("XSHE", InstrumentType.INDEX, "399001", "深证成指", "SZSE Component Index", MarketID.XSHG, "CNY", True, {"twelveData": "399001.SZ", "finnhub": "399001.SZ", "serverBridge": "XSHE:INDEX:399001"}),
    _inst("XSHE", InstrumentType.INDEX, "399006", "创业板指", "ChiNext Index", MarketID.XSHG, "CNY", True, {"twelveData": "399006.SZ", "finnhub": "399006.SZ", "serverBridge": "XSHE:INDEX:399006"}),
    _inst("XSHG", InstrumentType.INDEX, "000300", "沪深300", "CSI 300 Index", MarketID.XSHG, "CNY", True, {"twelveData": "000300.SS", "finnhub": "000300.SS", "serverBridge": "XSHG:INDEX:000300"}),
    _inst("XHKG", InstrumentType.INDEX, "HSI", "恒生指数", "Hang Seng Index", MarketID.XHKG, "HKD", True, {"twelveData": "HSI", "finnhub": "^HSI", "serverBridge": "XHKG:INDEX:HSI"}),
    _inst("XHKG", InstrumentType.INDEX, "HSTECH", "恒生科技", "Hang Seng TECH Index", MarketID.XHKG, "HKD", True, {"twelveData": "HSTECH", "finnhub": "^HSTECH", "serverBridge": "XHKG:INDEX:HSTECH"}),
    _inst("XHKG", InstrumentType.INDEX, "HSCEI", "国企指数", "Hang Seng China Enterprises", MarketID.XHKG, "HKD", True, {"twelveData": "HSCEI", "finnhub": "^HSCE", "serverBridge": "XHKG:INDEX:HSCEI"}),
    _inst("XNAS", InstrumentType.INDEX, "SPX", "标普500", "S&P 500", MarketID.XNAS, "USD", True, {"twelveData": "SPX", "finnhub": "^GSPC", "serverBridge": "XNAS:INDEX:SPX"}),
    _inst("XNAS", InstrumentType.INDEX, "IXIC", "纳斯达克", "Nasdaq Composite", MarketID.XNAS, "USD", True, {"twelveData": "IXIC", "finnhub": "^IXIC", "serverBridge": "XNAS:INDEX:IXIC"}),
    _inst("XNAS", InstrumentType.INDEX, "NDX", "纳指100", "Nasdaq 100", MarketID.XNAS, "USD", True, {"twelveData": "NDX", "finnhub": "^NDX", "serverBridge": "XNAS:INDEX:NDX"}),
    _inst("XNYS", InstrumentType.INDEX, "DJI", "道琼斯", "Dow Jones Industrial Average", MarketID.XNAS, "USD", True, {"twelveData": "DJI", "finnhub": "^DJI", "serverBridge": "XNYS:INDEX:DJI"}),
    _inst("XTKS", InstrumentType.INDEX, "N225", "日经225", "Nikkei 225", MarketID.XTKS, "JPY", True, {"twelveData": "N225", "finnhub": "^N225", "serverBridge": "XTKS:INDEX:N225"}),
    _inst("XTKS", InstrumentType.INDEX, "TOPIX", "东证指数", "TOPIX", MarketID.XTKS, "JPY", True, {"twelveData": "TOPIX", "finnhub": "^TOPX", "serverBridge": "XTKS:INDEX:TOPIX"}),
    _inst("XKRX", InstrumentType.INDEX, "KS11", "韩国综合", "KOSPI", MarketID.XKRX, "KRW", True, {"twelveData": "KS11", "finnhub": "^KS11", "serverBridge": "XKRX:INDEX:KS11"}),
    _inst("XKRX", InstrumentType.INDEX, "KQ11", "科斯达克", "KOSDAQ", MarketID.XKRX, "KRW", True, {"twelveData": "KQ11", "finnhub": "^KQ11", "serverBridge": "XKRX:INDEX:KQ11"}),
    # Default Watchlist Equities
    _inst("XNAS", InstrumentType.STOCK, "AAPL", "苹果", "Apple Inc.", MarketID.XNAS, "USD", False, {"twelveData": "AAPL", "finnhub": "AAPL", "serverBridge": "XNAS:STOCK:AAPL"}),
    _inst("XNAS", InstrumentType.STOCK, "MSFT", "微软", "Microsoft Corp.", MarketID.XNAS, "USD", False, {"twelveData": "MSFT", "finnhub": "MSFT", "serverBridge": "XNAS:STOCK:MSFT"}),
    _inst("XNAS", InstrumentType.STOCK, "NVDA", "英伟达", "NVIDIA Corp.", MarketID.XNAS, "USD", False, {"twelveData": "NVDA", "finnhub": "NVDA", "serverBridge": "XNAS:STOCK:NVDA"}),
    _inst("XHKG", InstrumentType.STOCK, "0700.HK", "腾讯控股", "Tencent Holdings", MarketID.XHKG, "HKD", False, {"twelveData": "0700:HKEX", "finnhub": "0700.HK", "serverBridge": "XHKG:STOCK:0700.HK"}),
    _inst("XHKG", InstrumentType.STOCK, "9988.HK", "阿里巴巴-W", "Alibaba Group", MarketID.XHKG, "HKD", False, {"twelveData": "9988:HKEX", "finnhub": "9988.HK", "serverBridge": "XHKG:STOCK:9988.HK"}),
    _inst("XSHG", InstrumentType.STOCK, "600519", "贵州茅台", "Kweichow Moutai", MarketID.XSHG, "CNY", False, {"twelveData": "600519:SS", "finnhub": "600519.SS", "alias": "600519.SS", "serverBridge": "XSHG:STOCK:600519"}),
    _inst("XSHE", InstrumentType.STOCK, "000001", "平安银行", "Ping An Bank", MarketID.XSHG, "CNY", False, {"twelveData": "000001:SZ", "finnhub": "000001.SZ", "alias": "000001.SZ", "serverBridge": "XSHE:STOCK:000001"}),
    _inst("XTKS", InstrumentType.STOCK, "7203.T", "丰田汽车", "Toyota Motor Corp.", MarketID.XTKS, "JPY", False, {"twelveData": "7203:TSE", "finnhub": "7203.T", "serverBridge": "XTKS:STOCK:7203.T"}),
    _inst("XKRX", InstrumentType.STOCK, "005930.KS", "三星电子", "Samsung Electronics", MarketID.XKRX, "KRW", False, {"twelveData": "005930:KRX", "finnhub": "005930.KS", "serverBridge": "XKRX:STOCK:005930.KS"}),
]

_CATALOG_BY_ID: dict[str, Instrument] = {item.id: item for item in DEFAULT_INSTRUMENTS}

_DEMO_BASELINES: dict[str, float] = {
    "XSHG:INDEX:000001": 3395.0,
    "XSHE:INDEX:399001": 10780.0,
    "XSHE:INDEX:399006": 2260.0,
    "XSHG:INDEX:000300": 3960.0,
    "XHKG:INDEX:HSI": 19860.0,
    "XHKG:INDEX:HSTECH": 4460.0,
    "XHKG:INDEX:HSCEI": 7120.0,
    "XNAS:INDEX:SPX": 6085.0,
    "XNAS:INDEX:IXIC": 19820.0,
    "XNAS:INDEX:NDX": 21610.0,
    "XNYS:INDEX:DJI": 44650.0,
    "XTKS:INDEX:N225": 39120.0,
    "XTKS:INDEX:TOPIX": 2735.0,
    "XKRX:INDEX:KS11": 2445.0,
    "XKRX:INDEX:KQ11": 672.0,
    "XNAS:STOCK:AAPL": 242.5,
    "XNAS:STOCK:MSFT": 443.2,
    "XNAS:STOCK:NVDA": 142.8,
    "XHKG:STOCK:0700.HK": 412.6,
    "XHKG:STOCK:9988.HK": 86.4,
    "XSHG:STOCK:600519": 1528.0,
    "XSHE:STOCK:000001": 11.68,
    "XTKS:STOCK:7203.T": 2795.0,
    "XKRX:STOCK:005930.KS": 54200.0,
}


def resolve_instrument_metadata(raw_id: str) -> Instrument:
    """Strictly parse MIC:TYPE:SYMBOL and return catalog or derived metadata."""
    normalized = raw_id.strip().upper()
    if not INSTRUMENT_ID_RE.match(normalized):
        raise AppError(
            400,
            "INVALID_INSTRUMENT_ID",
            f"Invalid InstrumentID {raw_id!r}; expected MIC:TYPE:SYMBOL",
        )
    if normalized in _CATALOG_BY_ID:
        return _CATALOG_BY_ID[normalized]

    mic, type_str, symbol = normalized.split(":", 2)
    inst_type = InstrumentType(type_str)
    market_id, currency = _VENUE_TO_MARKET.get(mic, (MarketID.XNAS, "USD"))
    return Instrument(
        id=normalized,
        venueMIC=mic,
        type=inst_type,
        symbol=symbol,
        displayNameZh=symbol,
        displayNameEn=symbol,
        marketId=market_id,
        currency=currency,
        isIndex=(inst_type == InstrumentType.INDEX),
        defaultProviderSymbols={"serverBridge": normalized},
    )


def search_instruments(q: str = "", market: str | None = None) -> list[Instrument]:
    """Search instruments while preserving distinct venue MIC identities."""
    pool = DEFAULT_INSTRUMENTS
    if market and market.strip():
        target = market.strip().upper()
        if target in {m.value for m in MarketID}:
            pool = [item for item in pool if item.marketId.value == target or item.venueMIC == target]
        else:
            pool = [item for item in pool if item.venueMIC == target]

    query = q.strip().lower()
    if not query:
        return list(pool)

    return [
        item
        for item in pool
        if query in item.id.lower()
        or query in item.symbol.lower()
        or query in item.displayNameZh.lower()
        or query in item.displayNameEn.lower()
        or any(query in alias.lower() for alias in item.defaultProviderSymbols.values())
    ]


def _is_finite_number(val: Any) -> bool:
    return isinstance(val, (int, float)) and not isinstance(val, bool) and math.isfinite(float(val))


def _to_float(val: Any) -> float | None:
    if val is None or isinstance(val, bool):
        return None
    if isinstance(val, (int, float)):
        f = float(val)
        return f if math.isfinite(f) else None
    if isinstance(val, str):
        s = val.strip()
        if not s:
            return None
        try:
            f = float(s)
            return f if math.isfinite(f) else None
        except ValueError:
            return None
    return None


def _parse_retry_after_header(headers: httpx.Headers) -> float | None:
    raw = (headers.get("Retry-After") or "").strip()
    if not raw:
        return None
    try:
        secs = float(raw)
        return secs if secs > 0 and math.isfinite(secs) else None
    except ValueError:
        pass
    try:
        parsed_dt = email.utils.parsedate_to_datetime(raw)
        if parsed_dt.tzinfo is None:
            parsed_dt = parsed_dt.replace(tzinfo=dt.timezone.utc)
        delta = (parsed_dt - dt.datetime.now(dt.timezone.utc)).total_seconds()
        return round(delta, 2) if delta > 0 else None
    except Exception:
        return None


def _parse_twelvedata_timestamp(item: dict[str, Any], tz_name: str) -> dt.datetime | None:
    ts_val = _to_float(item.get("timestamp"))
    if ts_val is not None and ts_val > 0:
        return dt.datetime.fromtimestamp(ts_val, tz=dt.timezone.utc)
    dt_str = item.get("datetime")
    if isinstance(dt_str, str) and dt_str.strip():
        raw = dt_str.strip()
        for fmt in ("%Y-%m-%d %H:%M:%S", "%Y-%m-%d"):
            try:
                parsed = dt.datetime.strptime(raw, fmt)
                import zoneinfo

                tz = zoneinfo.ZoneInfo(tz_name)
                return parsed.replace(tzinfo=tz).astimezone(dt.timezone.utc)
            except Exception:
                continue
    return None


def sanitize_raw_quote(
    raw: dict[str, Any],
    *,
    expected: Instrument,
    received_at: dt.datetime,
    existing_cached: QuoteSnapshot | None = None,
    market_eval: MarketEvaluation | None = None,
) -> QuoteSnapshot | None:
    """Validate and normalize a raw quote dict; returns None if dirty, mismatched, or stale."""
    incoming_id = str(raw.get("instrumentID") or expected.id).strip().upper()
    if incoming_id != expected.id:
        return None

    price = _to_float(raw.get("price"))
    if price is None or price <= 0:
        return None

    source_ts = raw.get("sourceTimestamp")
    if isinstance(source_ts, (int, float)) and not isinstance(source_ts, bool):
        if not math.isfinite(float(source_ts)) or float(source_ts) <= 0:
            return None
        source_ts = dt.datetime.fromtimestamp(float(source_ts), tz=dt.timezone.utc)
    elif isinstance(source_ts, str):
        s = source_ts.strip()
        if s.endswith("Z"):
            s = s[:-1] + "+00:00"
        try:
            source_ts = dt.datetime.fromisoformat(s)
        except ValueError:
            return None

    if not isinstance(source_ts, dt.datetime):
        return None
    if source_ts.tzinfo is None:
        source_ts = source_ts.replace(tzinfo=dt.timezone.utc)
    else:
        source_ts = source_ts.astimezone(dt.timezone.utc)

    recv_utc = (
        received_at.astimezone(dt.timezone.utc)
        if received_at.tzinfo
        else received_at.replace(tzinfo=dt.timezone.utc)
    )
    if source_ts.timestamp() <= 0 or source_ts > recv_utc + dt.timedelta(seconds=300):
        return None

    if existing_cached is not None:
        cached_src = existing_cached.sourceTimestamp.astimezone(dt.timezone.utc)
        if source_ts < cached_src or recv_utc < cached_src:
            return None

    raw_currency = str(raw.get("currency") or "").strip()
    incoming_upper = raw_currency.upper()
    expected_upper = expected.currency.upper()
    if expected.isIndex:
        if incoming_upper in {"", "POINTS", "PTS"}:
            resolved_currency = "points"
        elif incoming_upper == expected_upper:
            resolved_currency = raw_currency
        else:
            return None
    else:
        if not incoming_upper or incoming_upper != expected_upper:
            return None
        resolved_currency = expected.currency

    prev_close = _to_float(raw.get("previousRegularClose"))
    if prev_close is not None and prev_close > 0:
        clean_prev: float | None = prev_close
        explicit_change = _to_float(raw.get("change"))
        clean_change: float | None = explicit_change if explicit_change is not None else (price - prev_close)
        explicit_pct = _to_float(raw.get("changePercent"))
        clean_pct: float | None = (
            explicit_pct if explicit_pct is not None else ((price - prev_close) / prev_close) * 100.0
        )
    else:
        clean_prev = None
        clean_change = None
        clean_pct = None

    ext_price = _to_float(raw.get("extendedPrice"))
    if ext_price is not None and ext_price > 0:
        clean_ext_price: float | None = ext_price
        ext_chg = _to_float(raw.get("extendedChange"))
        clean_ext_chg: float | None = ext_chg if ext_chg is not None else (ext_price - price)
        ext_pct = _to_float(raw.get("extendedChangePercent"))
        clean_ext_pct: float | None = (
            ext_pct if ext_pct is not None else ((ext_price - price) / price) * 100.0
        )
        clean_ext_basis: str | None = raw.get("extendedBasisLabel") or "相对常规收盘"
    else:
        clean_ext_price = None
        clean_ext_chg = None
        clean_ext_pct = None
        clean_ext_basis = None

    day_high = _to_float(raw.get("dayHigh"))
    clean_high = day_high if day_high is not None and day_high > 0 else None
    day_low = _to_float(raw.get("dayLow"))
    clean_low = day_low if day_low is not None and day_low > 0 else None
    vol = _to_float(raw.get("volume"))
    clean_vol = vol if vol is not None and vol >= 0 else None

    raw_delay = raw.get("delaySeconds")
    clean_delay = int(raw_delay) if isinstance(raw_delay, int) and not isinstance(raw_delay, bool) and raw_delay >= 0 else None

    raw_session = raw.get("session")
    if isinstance(raw_session, SessionType):
        session = raw_session
    elif isinstance(raw_session, str):
        try:
            session = SessionType(raw_session.strip().upper())
        except ValueError:
            session = SessionType.UNKNOWN
    elif market_eval and market_eval.currentSession is not None:
        session = market_eval.currentSession.type
    else:
        session = SessionType.UNKNOWN

    raw_quality = raw.get("quality")
    if isinstance(raw_quality, QuoteQuality):
        quality = raw_quality
    elif isinstance(raw_quality, str):
        try:
            quality = QuoteQuality(raw_quality.strip().upper())
        except ValueError:
            quality = QuoteQuality.DELAYED
    else:
        quality = QuoteQuality.DELAYED

    if market_eval is not None and market_eval.status in _CLOSED_MARKET_STATUSES:
        if quality in {QuoteQuality.REALTIME, QuoteQuality.DELAYED}:
            quality = QuoteQuality.EOD

    display_name = str(raw.get("displayName") or "").strip() or expected.displayNameZh
    provider = str(raw.get("provider") or "marketwrist-server").strip() or "marketwrist-server"

    return QuoteSnapshot(
        instrumentID=expected.id,
        displayName=display_name,
        price=price,
        currency=resolved_currency,
        previousRegularClose=clean_prev,
        change=clean_change,
        changePercent=clean_pct,
        extendedPrice=clean_ext_price,
        extendedChange=clean_ext_chg,
        extendedChangePercent=clean_ext_pct,
        extendedBasisLabel=clean_ext_basis,
        session=session,
        sourceTimestamp=source_ts,
        receivedAt=recv_utc,
        provider=provider,
        quality=quality,
        delaySeconds=clean_delay,
        dayHigh=clean_high,
        dayLow=clean_low,
        volume=clean_vol,
    )


def _demo_seed(instrument_id: str) -> int:
    digest = hashlib.sha256(instrument_id.encode("utf-8")).digest()
    return int.from_bytes(digest[:4], "big")


def _build_demo_snapshot(
    meta: Instrument,
    now_utc: dt.datetime,
    market_eval: MarketEvaluation,
) -> QuoteSnapshot:
    baseline = _DEMO_BASELINES.get(meta.id, 100.0)
    minute_bucket = int(now_utc.timestamp() // 60)
    seed = _demo_seed(meta.id)
    delta_ratio = (((minute_bucket + seed) % 21) - 10) * 0.0012
    price = round(baseline * (1.0 + delta_ratio), 2)
    session = market_eval.currentSession.type if market_eval.currentSession else SessionType.UNKNOWN

    ext_price: float | None = None
    ext_basis: str | None = None
    if session in {SessionType.PRE_MARKET, SessionType.AFTER_HOURS}:
        ext_price = round(price * 1.0025, 2)
        ext_basis = "相对常规收盘"

    raw = {
        "instrumentID": meta.id,
        "displayName": meta.displayNameZh,
        "price": price,
        "currency": "points" if meta.isIndex else meta.currency,
        "previousRegularClose": baseline,
        "extendedPrice": ext_price,
        "extendedBasisLabel": ext_basis,
        "session": session,
        "sourceTimestamp": now_utc.replace(microsecond=0),
        "provider": "demo-preview",
        "quality": QuoteQuality.DEMO_PREVIEW,
        "delaySeconds": None,
        "dayHigh": round(max(price, baseline * 1.009), 2),
        "dayLow": round(min(price, baseline * 0.991), 2),
        "volume": float(1_000_000 + (seed % 5_000_000)) if not meta.isIndex else None,
    }
    snap = sanitize_raw_quote(raw, expected=meta, received_at=now_utc, market_eval=market_eval)
    assert snap is not None
    return snap


def _build_demo_intraday_points(
    meta: Instrument,
    now_utc: dt.datetime,
    count: int = 24,
) -> list[tuple[dt.datetime, float]]:
    baseline = _DEMO_BASELINES.get(meta.id, 100.0)
    seed = _demo_seed(meta.id) % 17
    anchor = now_utc.replace(second=0, microsecond=0)
    points: list[tuple[dt.datetime, float]] = []
    for idx in range(count):
        ts = anchor + dt.timedelta(minutes=(idx - count + 1) * 5)
        wave = math.sin(idx * 0.45 + seed) * 0.006 + (idx - count / 2) * 0.0004
        price = round(baseline * (1.0 + wave), 2)
        if price > 0:
            points.append((ts, price))
    return points


class QuoteService:
    """Coordinates provider adapters, quote sanitization, SQLite caching, and 429 fallback."""

    def __init__(
        self,
        settings: Settings,
        storage: SQLiteStorage,
        calendars: CalendarService,
        http_client: httpx.AsyncClient | None = None,
    ) -> None:
        self.settings = settings
        self.storage = storage
        self.calendars = calendars
        self._owns_client = http_client is None
        self._http = http_client or httpx.AsyncClient(
            timeout=httpx.Timeout(settings.http_timeout_seconds),
            follow_redirects=False,
        )
        self._backoff_until: dict[str, float] = {}

    async def close(self) -> None:
        if self._owns_client:
            await self._http.aclose()

    def _active_backoff_seconds(self, provider: str) -> float | None:
        until = self._backoff_until.get(provider)
        if until is None:
            return None
        remaining = until - time.monotonic()
        if remaining <= 0:
            self._backoff_until.pop(provider, None)
            return None
        return round(remaining, 2)

    async def get_quotes_batch(
        self,
        raw_ids: list[str],
        *,
        now_utc: dt.datetime | None = None,
    ) -> QuoteBatchResponse:
        evaluated_at = (
            now_utc.astimezone(dt.timezone.utc)
            if now_utc is not None and now_utc.tzinfo is not None
            else dt.datetime.now(dt.timezone.utc)
        ).replace(microsecond=0)

        if len(raw_ids) > self.settings.max_batch_size:
            raise AppError(
                400,
                "BATCH_LIMIT_EXCEEDED",
                f"Batch exceeds maximum allowed size of {self.settings.max_batch_size} instruments",
            )

        if not raw_ids:
            return QuoteBatchResponse(
                quotes=[],
                providerMode=self.settings.provider_mode,
                evaluatedAt=evaluated_at,
                message=(
                    "Provider mode is clock_only; external market quotes are disabled."
                    if self.settings.provider_mode == "clock_only"
                    else None
                ),
            )

        # Deduplicate preserving request order while validating MIC:TYPE:SYMBOL syntax.
        ordered_metas: list[Instrument] = []
        seen_ids: set[str] = set()
        for raw_id in raw_ids:
            meta = resolve_instrument_metadata(raw_id)
            if meta.id not in seen_ids:
                seen_ids.add(meta.id)
                ordered_metas.append(meta)

        mode = self.settings.provider_mode
        if mode == "clock_only":
            return QuoteBatchResponse(
                quotes=[],
                providerMode="clock_only",
                evaluatedAt=evaluated_at,
                message="Provider mode is clock_only; external market quotes are disabled.",
            )

        market_evals = {
            m.marketId: m for m in self.calendars.evaluate_all(evaluated_at=evaluated_at)
        }

        if mode == "demo_preview":
            quotes: list[QuoteSnapshot] = []
            for meta in ordered_metas:
                ev = market_evals[meta.marketId]
                snap = _build_demo_snapshot(meta, evaluated_at, ev)
                self.storage.upsert_quote(snap, cached_at_epoch=time.time())
                demo_pts = _build_demo_intraday_points(meta, evaluated_at)
                self.storage.append_intraday_points(
                    instrument_id=meta.id,
                    trade_date=ev.tradeDate,
                    currency=snap.currency,
                    previous_regular_close=snap.previousRegularClose,
                    points=demo_pts,
                    provider="demo-preview",
                    quality=QuoteQuality.DEMO_PREVIEW,
                    delay_seconds=None,
                )
                quotes.append(snap)
            return QuoteBatchResponse(
                quotes=quotes,
                providerMode="demo_preview",
                evaluatedAt=evaluated_at,
                message="Demo preview quotes only; not real-time market data.",
            )

        # Live upstream modes: twelvedata / finnhub
        cached_map = self.storage.get_cached_quotes([m.id for m in ordered_metas])
        now_epoch = time.time()
        ttl = float(self.settings.quote_cache_ttl_seconds)

        fresh_results: dict[str, QuoteSnapshot] = {}
        to_fetch: list[Instrument] = []
        for meta in ordered_metas:
            entry = cached_map.get(meta.id)
            if entry is not None:
                snap, cached_epoch = entry
                if (now_epoch - cached_epoch) <= ttl:
                    fresh_results[meta.id] = snap
                    continue
            to_fetch.append(meta)

        if to_fetch:
            backoff_rem = self._active_backoff_seconds(mode)
            if backoff_rem is not None:
                return self._handle_upstream_429(
                    ordered_metas=ordered_metas,
                    fresh_results=fresh_results,
                    cached_map=cached_map,
                    market_evals=market_evals,
                    evaluated_at=evaluated_at,
                    retry_after=backoff_rem,
                )

            try:
                if mode == "twelvedata":
                    fetched = await self._fetch_twelvedata(to_fetch, evaluated_at, cached_map, market_evals)
                elif mode == "finnhub":
                    fetched = await self._fetch_finnhub(to_fetch, evaluated_at, cached_map, market_evals)
                else:
                    fetched = {}
            except _UpstreamRateLimitError as exc:
                retry_sec = exc.retry_after or 30.0
                self._backoff_until[mode] = time.monotonic() + retry_sec
                return self._handle_upstream_429(
                    ordered_metas=ordered_metas,
                    fresh_results=fresh_results,
                    cached_map=cached_map,
                    market_evals=market_evals,
                    evaluated_at=evaluated_at,
                    retry_after=retry_sec,
                )

            for inst_id, snap in fetched.items():
                stored = self.storage.upsert_quote(snap, cached_at_epoch=now_epoch)
                if stored:
                    fresh_results[inst_id] = snap
                    ev = market_evals[resolve_instrument_metadata(inst_id).marketId]
                    self.storage.append_intraday_points(
                        instrument_id=inst_id,
                        trade_date=ev.tradeDate,
                        currency=snap.currency,
                        previous_regular_close=snap.previousRegularClose,
                        points=[(snap.sourceTimestamp, snap.price)],
                        provider=snap.provider,
                        quality=snap.quality,
                        delay_seconds=snap.delaySeconds,
                    )
                elif inst_id in cached_map:
                    fresh_results[inst_id] = cached_map[inst_id][0]

            # Preserve newer cached quotes when upstream payload was rejected as stale/dirty.
            for meta in to_fetch:
                if meta.id not in fresh_results and meta.id in cached_map:
                    fresh_results[meta.id] = self._preserve_cached_quote(
                        cached_map[meta.id][0],
                        market_evals[meta.marketId],
                        evaluated_at,
                    )

        ordered_quotes = [fresh_results[m.id] for m in ordered_metas if m.id in fresh_results]
        return QuoteBatchResponse(
            quotes=ordered_quotes,
            providerMode=mode,
            evaluatedAt=evaluated_at,
        )

    @staticmethod
    def _preserve_cached_quote(
        cached_snap: QuoteSnapshot,
        market_eval: MarketEvaluation,
        evaluated_at: dt.datetime,
    ) -> QuoteSnapshot:
        if cached_snap.quality == QuoteQuality.DEMO_PREVIEW:
            return cached_snap
        if market_eval.status in _CLOSED_MARKET_STATUSES:
            if cached_snap.quality in {QuoteQuality.REALTIME, QuoteQuality.DELAYED}:
                return cached_snap.model_copy(update={"quality": QuoteQuality.EOD})
            return cached_snap
        max_age = 300.0 + float(max(0, cached_snap.delaySeconds or 0))
        age = (evaluated_at - cached_snap.sourceTimestamp.astimezone(dt.timezone.utc)).total_seconds()
        if age > max_age:
            return cached_snap.model_copy(update={"quality": QuoteQuality.STALE})
        return cached_snap

    def _handle_upstream_429(
        self,
        *,
        ordered_metas: list[Instrument],
        fresh_results: dict[str, QuoteSnapshot],
        cached_map: dict[str, tuple[QuoteSnapshot, float]],
        market_evals: dict[MarketID, MarketEvaluation],
        evaluated_at: dt.datetime,
        retry_after: float,
    ) -> QuoteBatchResponse:
        fallback_quotes: list[QuoteSnapshot] = []
        for meta in ordered_metas:
            if meta.id in fresh_results:
                fallback_quotes.append(fresh_results[meta.id])
            elif meta.id in cached_map:
                cached_snap = cached_map[meta.id][0]
                ev = market_evals[meta.marketId]
                if ev.status in _CLOSED_MARKET_STATUSES:
                    quality = QuoteQuality.EOD if cached_snap.quality != QuoteQuality.DEMO_PREVIEW else cached_snap.quality
                else:
                    quality = QuoteQuality.STALE if cached_snap.quality != QuoteQuality.DEMO_PREVIEW else cached_snap.quality
                fallback_quotes.append(cached_snap.model_copy(update={"quality": quality}))

        if fallback_quotes:
            return QuoteBatchResponse(
                quotes=fallback_quotes,
                providerMode=self.settings.provider_mode,
                evaluatedAt=evaluated_at,
                message=f"Upstream rate limited; serving cached quotes (retryAfter={retry_after}s)",
            )

        header_secs = str(max(1, math.ceil(retry_after)))
        raise AppError(
            status_code=429,
            code="UPSTREAM_RATE_LIMITED",
            message="Upstream quote provider rate limit exceeded",
            retry_after=retry_after,
            headers={"Retry-After": header_secs},
        )

    async def _fetch_twelvedata(
        self,
        instruments: list[Instrument],
        received_at: dt.datetime,
        cached_map: dict[str, tuple[QuoteSnapshot, float]],
        market_evals: dict[MarketID, MarketEvaluation],
    ) -> dict[str, QuoteSnapshot]:
        api_key = self.settings.twelvedata_api_key
        if not api_key:
            raise AppError(
                503,
                "PROVIDER_NOT_CONFIGURED",
                "MW_TWELVEDATA_API_KEY is not configured for twelvedata provider mode",
            )

        results: dict[str, QuoteSnapshot] = {}
        # Chunk up to 8 instruments per Twelve Data request.
        for idx in range(0, len(instruments), 8):
            chunk = instruments[idx : idx + 8]
            symbol_to_meta = {
                meta.defaultProviderSymbols.get("twelveData", meta.symbol): meta for meta in chunk
            }
            symbols_param = ",".join(symbol_to_meta.keys())
            try:
                resp = await self._http.get(
                    "https://api.twelvedata.com/quote",
                    params={"symbol": symbols_param, "apikey": api_key},
                    headers={"Accept": "application/json"},
                )
            except httpx.HTTPError as exc:
                logger.warning("TwelveData HTTP error (%s)", type(exc).__name__)
                raise AppError(503, "UPSTREAM_UNAVAILABLE", "Quote upstream request failed") from exc

            if resp.status_code == 429:
                raise _UpstreamRateLimitError(_parse_retry_after_header(resp.headers))
            if resp.status_code in (401, 403):
                raise AppError(503, "UPSTREAM_AUTH_FAILED", "Upstream quote provider authentication failed")
            if resp.status_code >= 500:
                raise AppError(503, "UPSTREAM_UNAVAILABLE", f"Upstream returned HTTP {resp.status_code}")
            if not (200 <= resp.status_code < 300):
                continue

            try:
                payload = resp.json()
            except ValueError:
                continue

            if isinstance(payload, dict) and "code" in payload and "close" not in payload:
                if payload.get("code") == 429:
                    raise _UpstreamRateLimitError(_parse_retry_after_header(resp.headers))
                if payload.get("code") in (401, 403):
                    raise AppError(503, "UPSTREAM_AUTH_FAILED", "Upstream quote provider authentication failed")
                continue

            if len(symbol_to_meta) == 1 and isinstance(payload, dict) and ("close" in payload or "price" in payload):
                single_meta = next(iter(symbol_to_meta.values()))
                snap = self._normalize_twelvedata_item(
                    payload, single_meta, received_at, cached_map, market_evals
                )
                if snap is not None:
                    results[single_meta.id] = snap
            elif isinstance(payload, dict):
                for sym_key, item in payload.items():
                    if not isinstance(item, dict):
                        continue
                    if item.get("code") == 429:
                        raise _UpstreamRateLimitError(_parse_retry_after_header(resp.headers))
                    if item.get("code") in (401, 403):
                        raise AppError(503, "UPSTREAM_AUTH_FAILED", "Upstream quote provider authentication failed")
                    meta = symbol_to_meta.get(sym_key)
                    if meta is None:
                        continue
                    snap = self._normalize_twelvedata_item(
                        item, meta, received_at, cached_map, market_evals
                    )
                    if snap is not None:
                        results[meta.id] = snap

        return results

    def _normalize_twelvedata_item(
        self,
        item: dict[str, Any],
        meta: Instrument,
        received_at: dt.datetime,
        cached_map: dict[str, tuple[QuoteSnapshot, float]],
        market_evals: dict[MarketID, MarketEvaluation],
    ) -> QuoteSnapshot | None:
        ev = market_evals[meta.marketId]
        tz_name = ev.timezoneIdentifier
        source_ts = _parse_twelvedata_timestamp(item, tz_name)
        price_val = _to_float(item.get("close") if item.get("close") is not None else item.get("price"))
        is_open = item.get("is_market_open")
        quality = QuoteQuality.EOD if is_open is False else QuoteQuality.DELAYED
        session = (
            ev.currentSession.type
            if ev.currentSession is not None
            else (SessionType.REGULAR if is_open is True else SessionType.UNKNOWN)
        )
        raw = {
            "instrumentID": meta.id,
            "displayName": meta.displayNameZh,
            "price": price_val,
            "currency": item.get("currency") or ("points" if meta.isIndex else meta.currency),
            "previousRegularClose": item.get("previous_close"),
            "change": item.get("change"),
            "changePercent": item.get("percent_change"),
            "session": session,
            "sourceTimestamp": source_ts,
            "provider": "twelve-data",
            "quality": quality,
            "delaySeconds": None,
            "dayHigh": item.get("high"),
            "dayLow": item.get("low"),
            "volume": item.get("volume"),
        }
        existing = cached_map[meta.id][0] if meta.id in cached_map else None
        return sanitize_raw_quote(raw, expected=meta, received_at=received_at, existing_cached=existing, market_eval=ev)

    async def _fetch_finnhub(
        self,
        instruments: list[Instrument],
        received_at: dt.datetime,
        cached_map: dict[str, tuple[QuoteSnapshot, float]],
        market_evals: dict[MarketID, MarketEvaluation],
    ) -> dict[str, QuoteSnapshot]:
        api_key = self.settings.finnhub_api_key
        if not api_key:
            raise AppError(
                503,
                "PROVIDER_NOT_CONFIGURED",
                "MW_FINNHUB_API_KEY is not configured for finnhub provider mode",
            )

        results: dict[str, QuoteSnapshot] = {}
        for meta in instruments:
            symbol = meta.defaultProviderSymbols.get("finnhub", meta.symbol)
            try:
                resp = await self._http.get(
                    "https://finnhub.io/api/v1/quote",
                    params={"symbol": symbol},
                    headers={"Accept": "application/json", "X-Finnhub-Token": api_key},
                )
            except httpx.HTTPError as exc:
                logger.warning("Finnhub HTTP error (%s)", type(exc).__name__)
                raise AppError(503, "UPSTREAM_UNAVAILABLE", "Quote upstream request failed") from exc

            if resp.status_code == 429:
                raise _UpstreamRateLimitError(_parse_retry_after_header(resp.headers))
            if resp.status_code in (401, 403):
                raise AppError(503, "UPSTREAM_AUTH_FAILED", "Upstream quote provider authentication failed")
            if resp.status_code >= 500:
                raise AppError(503, "UPSTREAM_UNAVAILABLE", f"Upstream returned HTTP {resp.status_code}")
            if not (200 <= resp.status_code < 300):
                continue

            try:
                payload = resp.json()
            except ValueError:
                continue
            if not isinstance(payload, dict):
                continue

            ev = market_evals[meta.marketId]
            ts_raw = _to_float(payload.get("t"))
            source_ts = (
                dt.datetime.fromtimestamp(ts_raw, tz=dt.timezone.utc)
                if ts_raw is not None and ts_raw > 0
                else None
            )
            raw = {
                "instrumentID": meta.id,
                "displayName": meta.displayNameZh,
                "price": payload.get("c"),
                "currency": "points" if meta.isIndex else meta.currency,
                "previousRegularClose": payload.get("pc"),
                "change": payload.get("d"),
                "changePercent": payload.get("dp"),
                "session": ev.currentSession.type if ev.currentSession else SessionType.UNKNOWN,
                "sourceTimestamp": source_ts,
                "provider": "finnhub",
                "quality": QuoteQuality.DELAYED,
                "delaySeconds": None,
                "dayHigh": payload.get("h"),
                "dayLow": payload.get("l"),
            }
            existing = cached_map[meta.id][0] if meta.id in cached_map else None
            snap = sanitize_raw_quote(
                raw, expected=meta, received_at=received_at, existing_cached=existing, market_eval=ev
            )
            if snap is not None:
                results[meta.id] = snap

        return results

    async def get_history(
        self,
        raw_instrument_id: str,
        *,
        range_param: str = "1d",
        now_utc: dt.datetime | None = None,
    ) -> HistorySeries:
        if range_param.strip().lower() != "1d":
            raise AppError(400, "UNSUPPORTED_RANGE", f"Unsupported history range {range_param!r}; only '1d' is supported")

        meta = resolve_instrument_metadata(raw_instrument_id)
        evaluated_at = (
            now_utc.astimezone(dt.timezone.utc)
            if now_utc is not None and now_utc.tzinfo is not None
            else dt.datetime.now(dt.timezone.utc)
        ).replace(microsecond=0)
        since_epoch = (evaluated_at - dt.timedelta(hours=24)).timestamp()

        if self.settings.provider_mode == "clock_only":
            return HistorySeries(
                instrumentID=meta.id,
                currency="points" if meta.isIndex else meta.currency,
                previousRegularClose=None,
                points=[],
                provider="clock-only",
                quality=QuoteQuality.UNAVAILABLE,
                delaySeconds=None,
                sampledAt=evaluated_at,
                range="1d",
                note="Provider mode is clock_only; intraday price history is unavailable.",
            )

        if self.settings.provider_mode == "demo_preview":
            ev = self.calendars.evaluate_single(meta.marketId, evaluated_at=evaluated_at)
            baseline = _DEMO_BASELINES.get(meta.id, 100.0)
            currency = "points" if meta.isIndex else meta.currency
            demo_pts = _build_demo_intraday_points(meta, evaluated_at)
            self.storage.append_intraday_points(
                instrument_id=meta.id,
                trade_date=ev.tradeDate,
                currency=currency,
                previous_regular_close=baseline,
                points=demo_pts,
                provider="demo-preview",
                quality=QuoteQuality.DEMO_PREVIEW,
                delay_seconds=None,
            )
            return HistorySeries(
                instrumentID=meta.id,
                currency=currency,
                previousRegularClose=baseline,
                points=[IntradayPoint(timestamp=ts, price=px) for ts, px in demo_pts],
                provider="demo-preview",
                quality=QuoteQuality.DEMO_PREVIEW,
                delaySeconds=None,
                sampledAt=evaluated_at,
                range="1d",
                note="5-minute deterministic demo preview samples; not live market data.",
            )

        stored = self.storage.get_intraday_history(meta.id, since_epoch=since_epoch)
        if stored is not None:
            stored.note = "Cached intraday samples from verified quote ingestion."
            return stored

        # If no points stored yet, attempt one quote sample fetch to bootstrap today's point without fabricating history.
        batch = await self.get_quotes_batch([meta.id], now_utc=evaluated_at)
        stored_after = self.storage.get_intraday_history(meta.id, since_epoch=since_epoch)
        if stored_after is not None:
            stored_after.note = "Cached intraday samples from verified quote ingestion."
            return stored_after

        if batch.quotes:
            q = batch.quotes[0]
            return HistorySeries(
                instrumentID=meta.id,
                currency=q.currency,
                previousRegularClose=q.previousRegularClose,
                points=[IntradayPoint(timestamp=q.sourceTimestamp, price=q.price)],
                provider=q.provider,
                quality=q.quality,
                delaySeconds=q.delaySeconds,
                sampledAt=evaluated_at,
                range="1d",
                note="Single latest snapshot sample available.",
            )

        return HistorySeries(
            instrumentID=meta.id,
            currency="points" if meta.isIndex else meta.currency,
            previousRegularClose=None,
            points=[],
            provider=self.settings.provider_mode,
            quality=QuoteQuality.UNAVAILABLE,
            delaySeconds=None,
            sampledAt=evaluated_at,
            range="1d",
            note="No verified intraday samples available yet.",
        )


class _UpstreamRateLimitError(Exception):
    def __init__(self, retry_after: float | None = None) -> None:
        super().__init__("Upstream rate limit (429)")
        self.retry_after = retry_after
