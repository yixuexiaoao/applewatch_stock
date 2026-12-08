"""FastAPI API v1 application entrypoint for MarketWrist server bridge."""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import re
import time
import uuid
import zoneinfo
from contextlib import asynccontextmanager
from typing import Any

import httpx
from fastapi import Depends, FastAPI, Query, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.gzip import GZipMiddleware
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

from .auth import AuthContext, authenticate_request
from .calendars import CalendarService, parse_local_date
from .config import Settings, configure_logging
from .models import (
    AppError,
    EconomicEvent,
    EconomicEventsResponse,
    ErrorResponse,
    HealthResponse,
    HistorySeries,
    InstrumentsResponse,
    MarketID,
    MarketsResponse,
    QuoteBatchRequest,
    QuoteBatchResponse,
    UserConfig,
    WidgetMarketSummary,
    WidgetQuoteSummary,
    WidgetSnapshotResponse,
)
from .quotes import QuoteService, search_instruments
from .rate_limit import SlidingWindowRateLimiter
from .storage import SQLiteStorage, etag_matches

_SAFE_REQUEST_ID_RE = re.compile(r"^[A-Za-z0-9._-]{1,64}$")

_STATIC_ECONOMIC_EVENT_SPECS: list[dict[str, Any]] = [
    {
        "id": "econ-us-fomc-2026-12-09",
        "titleZh": "美联储 FOMC 利率决议（静态示例）",
        "titleEn": "Federal Reserve FOMC Policy Statement (Static Example)",
        "marketId": MarketID.XNAS,
        "countryOrRegion": "US",
        "localDate": "2026-12-09",
        "localTime": "14:00",
        "timezone": "America/New_York",
        "source": "Board of Governors of the Federal Reserve System (Static Calendar Reference)",
        "sourceUrl": "https://www.federalreserve.gov/monetarypolicy/fomccalendars.htm",
        "impactLevel": "HIGH",
    },
    {
        "id": "econ-us-cpi-2026-12-10",
        "titleZh": "美国 CPI 消费者物价指数发布（静态示例）",
        "titleEn": "US BLS Consumer Price Index Release (Static Example)",
        "marketId": MarketID.XNAS,
        "countryOrRegion": "US",
        "localDate": "2026-12-10",
        "localTime": "08:30",
        "timezone": "America/New_York",
        "source": "U.S. Bureau of Labor Statistics (Static Schedule Reference)",
        "sourceUrl": "https://www.bls.gov/schedule/news_release/cpi.htm",
        "impactLevel": "HIGH",
    },
    {
        "id": "econ-cn-lpr-2026-12-21",
        "titleZh": "中国贷款市场报价利率 LPR 公布（静态示例）",
        "titleEn": "China Loan Prime Rate (LPR) Announcement (Static Example)",
        "marketId": MarketID.XSHG,
        "countryOrRegion": "CN",
        "localDate": "2026-12-21",
        "localTime": "09:15",
        "timezone": "Asia/Shanghai",
        "source": "中国人民银行 / 全国银行间同业拆借中心（静态示例日程）",
        "sourceUrl": "https://www.pbc.gov.cn/",
        "impactLevel": "MEDIUM",
    },
    {
        "id": "econ-jp-boj-2026-12-18",
        "titleZh": "日本央行货币政策会议决议（静态示例）",
        "titleEn": "Bank of Japan Monetary Policy Decision (Static Example)",
        "marketId": MarketID.XTKS,
        "countryOrRegion": "JP",
        "localDate": "2026-12-18",
        "localTime": "12:00",
        "timezone": "Asia/Tokyo",
        "source": "Bank of Japan Scheduled Meetings Reference (Static Example)",
        "sourceUrl": "https://www.boj.or.jp/en/mopo/mpmsche_minu/index.htm",
        "impactLevel": "HIGH",
    },
    {
        "id": "econ-kr-bok-2027-01-14",
        "titleZh": "韩国央行基准利率议息会议（静态示例）",
        "titleEn": "Bank of Korea Monetary Policy Board Meeting (Static Example)",
        "marketId": MarketID.XKRX,
        "countryOrRegion": "KR",
        "localDate": "2027-01-14",
        "localTime": "10:00",
        "timezone": "Asia/Seoul",
        "source": "Bank of Korea Scheduled Calendar Reference (Static Example)",
        "sourceUrl": "https://www.bok.or.kr/eng/main/main.do",
        "impactLevel": "MEDIUM",
    },
]


def _build_static_economic_events() -> list[EconomicEvent]:
    disclaimer = "静态可审计框架示例数据，仅标注官方日程来源与当地时间，不提供任何数值或涨跌预测。"
    events: list[EconomicEvent] = []
    for spec in _STATIC_ECONOMIC_EVENT_SPECS:
        local_date = dt.date.fromisoformat(spec["localDate"])
        hour_s, min_s = spec["localTime"].split(":")
        tz = zoneinfo.ZoneInfo(spec["timezone"])
        local_dt = dt.datetime(
            local_date.year, local_date.month, local_date.day, int(hour_s), int(min_s), tzinfo=tz
        )
        events.append(
            EconomicEvent(
                id=spec["id"],
                titleZh=spec["titleZh"],
                titleEn=spec["titleEn"],
                marketId=spec["marketId"],
                countryOrRegion=spec["countryOrRegion"],
                scheduledLocalTime=f"{spec['localDate']} {spec['localTime']}",
                timezone=spec["timezone"],
                scheduledAtUtc=local_dt.astimezone(dt.timezone.utc),
                source=spec["source"],
                sourceUrl=spec["sourceUrl"],
                impactLevel=spec["impactLevel"],
                isExampleStatic=True,
                disclaimer=disclaimer,
            )
        )
    return events


class _AppContainer:
    """Lazy-started runtime container so importing main does not touch disk until startup."""

    def __init__(
        self,
        settings: Settings,
        *,
        http_client: httpx.AsyncClient | None = None,
        rate_limiter: SlidingWindowRateLimiter | None = None,
    ) -> None:
        self.settings = settings
        self.logger = configure_logging(settings)
        self._injected_http = http_client
        self.rate_limiter = rate_limiter or SlidingWindowRateLimiter(
            limit_per_min=settings.rate_limit_per_min
        )
        self.calendars: CalendarService | None = None
        self.storage: SQLiteStorage | None = None
        self.quotes: QuoteService | None = None
        self.economic_events: list[EconomicEvent] = []
        self._started = False

    def ensure_started(self) -> None:
        if self._started:
            return
        if not self.settings.has_any_token:
            if self.settings.allow_unauthenticated_dev:
                self.logger.warning(
                    "MW_ALLOW_UNAUTHENTICATED_DEV=true and no tokens set; authentication is disabled for local development."
                )
            else:
                self.logger.warning(
                    "Neither MW_READ_TOKEN nor MW_WRITE_TOKEN is configured; authenticated /v1/* endpoints will return 401."
                )

        self.calendars = CalendarService(self.settings.calendars_dir)
        self.storage = SQLiteStorage(self.settings.db_path)
        self.quotes = QuoteService(
            settings=self.settings,
            storage=self.storage,
            calendars=self.calendars,
            http_client=self._injected_http,
        )
        self.economic_events = _build_static_economic_events()
        self._started = True
        self.logger.info(
            "MarketWrist server ready (version=%s, providerMode=%s, calendarsLoaded=%d)",
            self.settings.app_version,
            self.settings.provider_mode,
            self.calendars.count,
        )

    async def shutdown(self) -> None:
        if not self._started:
            return
        if self.quotes is not None:
            await self.quotes.close()
        if self.storage is not None:
            self.storage.close()
        self._started = False


def _json_etag(payload_obj: Any) -> str:
    encoded = json.dumps(payload_obj, sort_keys=True, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return f'"{hashlib.sha256(encoded).hexdigest()[:24]}"'


def _parse_iso_query_datetime(raw: str | None) -> dt.datetime | None:
    if raw is None or not raw.strip():
        return None
    s = raw.strip()
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    try:
        parsed = dt.datetime.fromisoformat(s)
    except ValueError as exc:
        raise AppError(400, "INVALID_DATETIME", f"Invalid ISO-8601 timestamp: {raw!r}") from exc
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.astimezone(dt.timezone.utc)


def _get_request_id(request: Request) -> str:
    rid = getattr(request.state, "request_id", None)
    if isinstance(rid, str) and rid:
        return rid
    generated = uuid.uuid4().hex
    request.state.request_id = generated
    return generated


def create_app(
    settings: Settings | None = None,
    *,
    http_client: httpx.AsyncClient | None = None,
    rate_limiter: SlidingWindowRateLimiter | None = None,
) -> FastAPI:
    """Create and configure a MarketWrist FastAPI application instance."""
    resolved_settings = settings or Settings.from_env()
    container = _AppContainer(
        resolved_settings,
        http_client=http_client,
        rate_limiter=rate_limiter,
    )

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        container.ensure_started()
        try:
            yield
        finally:
            await container.shutdown()

    fastapi_app = FastAPI(
        title="MarketWrist Server Bridge",
        version=resolved_settings.app_version,
        docs_url=None,
        redoc_url=None,
        openapi_url=None,
        lifespan=lifespan,
    )
    fastapi_app.state.container = container

    # Compression runs inside Request-ID middleware so every response carries X-Request-ID.
    fastapi_app.add_middleware(GZipMiddleware, minimum_size=500)

    @fastapi_app.middleware("http")
    async def request_id_and_logging_middleware(request: Request, call_next):
        incoming_id = (request.headers.get("X-Request-ID") or "").strip()
        request_id = incoming_id if _SAFE_REQUEST_ID_RE.match(incoming_id) else uuid.uuid4().hex
        request.state.request_id = request_id
        container.ensure_started()

        started = time.perf_counter()
        response = await call_next(request)
        elapsed_ms = (time.perf_counter() - started) * 1000.0
        response.headers["X-Request-ID"] = request_id
        container.logger.info(
            "%s %s -> %d (%.1fms) req=%s",
            request.method,
            request.url.path,
            response.status_code,
            elapsed_ms,
            request_id,
        )
        return response

    @fastapi_app.exception_handler(AppError)
    async def handle_app_error(request: Request, exc: AppError) -> JSONResponse:
        request_id = _get_request_id(request)
        body = ErrorResponse(
            code=exc.code,
            message=exc.message,
            retryAfter=exc.retry_after,
            requestId=request_id,
            currentRevision=exc.current_revision,
            currentETag=exc.current_etag,
        ).model_dump(exclude_none=False)
        if exc.current_revision is None:
            body.pop("currentRevision", None)
        if exc.current_etag is None:
            body.pop("currentETag", None)
        headers = dict(exc.headers)
        headers["X-Request-ID"] = request_id
        return JSONResponse(status_code=exc.status_code, content=body, headers=headers)

    @fastapi_app.exception_handler(RequestValidationError)
    async def handle_validation_error(request: Request, exc: RequestValidationError) -> JSONResponse:
        request_id = _get_request_id(request)
        first_err = exc.errors()[0] if exc.errors() else {}
        detail = first_err.get("msg", "Request validation failed")
        body = ErrorResponse(
            code="VALIDATION_ERROR",
            message=str(detail),
            retryAfter=None,
            requestId=request_id,
        ).model_dump(exclude={"currentRevision", "currentETag"})
        return JSONResponse(status_code=422, content=body, headers={"X-Request-ID": request_id})

    @fastapi_app.exception_handler(StarletteHTTPException)
    async def handle_http_exception(request: Request, exc: StarletteHTTPException) -> JSONResponse:
        request_id = _get_request_id(request)
        code_map = {
            401: "UNAUTHORIZED",
            403: "FORBIDDEN",
            404: "NOT_FOUND",
            405: "METHOD_NOT_ALLOWED",
            409: "CONFLICT",
            429: "RATE_LIMITED",
            503: "SERVICE_UNAVAILABLE",
        }
        body = ErrorResponse(
            code=code_map.get(exc.status_code, f"HTTP_{exc.status_code}"),
            message=str(exc.detail or "HTTP error"),
            retryAfter=None,
            requestId=request_id,
        ).model_dump(exclude={"currentRevision", "currentETag"})
        return JSONResponse(
            status_code=exc.status_code,
            content=body,
            headers={"X-Request-ID": request_id},
        )

    @fastapi_app.exception_handler(Exception)
    async def handle_unexpected_error(request: Request, exc: Exception) -> JSONResponse:
        request_id = _get_request_id(request)
        container.logger.error("Unhandled exception (%s) req=%s", type(exc).__name__, request_id)
        body = ErrorResponse(
            code="INTERNAL_ERROR",
            message="Internal server error",
            retryAfter=None,
            requestId=request_id,
        ).model_dump(exclude={"currentRevision", "currentETag"})
        return JSONResponse(status_code=500, content=body, headers={"X-Request-ID": request_id})

    def require_read(request: Request) -> AuthContext:
        container.ensure_started()
        ctx = authenticate_request(request, container.settings, required_scope="read")
        container.rate_limiter.enforce(ctx.client_key)
        return ctx

    def require_write(request: Request) -> AuthContext:
        container.ensure_started()
        ctx = authenticate_request(request, container.settings, required_scope="write")
        container.rate_limiter.enforce(ctx.client_key)
        return ctx

    @fastapi_app.get("/healthz", response_model=HealthResponse)
    async def healthz() -> HealthResponse:
        container.ensure_started()
        assert container.calendars is not None
        return HealthResponse(
            status="ok",
            version=container.settings.app_version,
            providerMode=container.settings.provider_mode,
            calendarsLoaded=container.calendars.count,
        )

    @fastapi_app.get("/v1/markets", response_model=MarketsResponse)
    async def get_markets(
        at: str | None = Query(default=None),
        include_overnight: bool = Query(default=False),
        _auth: AuthContext = Depends(require_read),
    ) -> MarketsResponse:
        assert container.calendars is not None
        evaluated_at = _parse_iso_query_datetime(at) or dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
        evaluations = container.calendars.evaluate_all(
            evaluated_at=evaluated_at,
            include_overnight=include_overnight,
        )
        return MarketsResponse(evaluatedAt=evaluated_at, markets=evaluations)

    @fastapi_app.get("/v1/calendars/{market}")
    async def get_calendar(
        market: str,
        request: Request,
        from_date: str | None = Query(default=None, alias="from"),
        to_date: str | None = Query(default=None, alias="to"),
        _auth: AuthContext = Depends(require_read),
    ) -> Response:
        assert container.calendars is not None
        payload, sha_hex, etag = container.calendars.get_calendar_response(
            market,
            from_date=from_date,
            to_date=to_date,
        )
        headers = {
            "ETag": etag,
            "X-Calendar-SHA256": sha_hex,
            "Cache-Control": "public, max-age=300",
        }
        if etag_matches(request.headers.get("If-None-Match"), etag):
            return Response(status_code=304, headers=headers)
        return JSONResponse(content=payload, headers=headers)

    @fastapi_app.get("/v1/instruments", response_model=InstrumentsResponse)
    async def get_instruments(
        q: str = Query(default=""),
        market: str | None = Query(default=None),
        _auth: AuthContext = Depends(require_read),
    ) -> InstrumentsResponse:
        hits = search_instruments(q=q, market=market)
        return InstrumentsResponse(count=len(hits), instruments=hits)

    @fastapi_app.post("/v1/quotes/batch", response_model=QuoteBatchResponse)
    async def post_quotes_batch(
        body: QuoteBatchRequest,
        request: Request,
        _auth: AuthContext = Depends(require_read),
    ) -> Response:
        assert container.quotes is not None
        batch_resp = await container.quotes.get_quotes_batch(body.instruments)
        etag = _json_etag(
            {
                "mode": batch_resp.providerMode,
                "quotes": [
                    {
                        "id": q.instrumentID,
                        "p": q.price,
                        "ts": q.sourceTimestamp.isoformat(),
                        "q": q.quality.value,
                    }
                    for q in batch_resp.quotes
                ],
            }
        )
        headers = {"ETag": etag, "Cache-Control": "private, max-age=15"}
        if etag_matches(request.headers.get("If-None-Match"), etag):
            return Response(status_code=304, headers=headers)
        return JSONResponse(content=batch_resp.model_dump(mode="json"), headers=headers)

    @fastapi_app.get("/v1/snapshot/widget", response_model=WidgetSnapshotResponse)
    async def get_widget_snapshot(
        request: Request,
        markets: str | None = Query(default=None),
        instruments: str | None = Query(default=None),
        _auth: AuthContext = Depends(require_read),
    ) -> Response:
        assert container.calendars is not None
        assert container.storage is not None
        assert container.quotes is not None

        now_utc = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
        cfg, _ = container.storage.get_config()

        if markets and markets.strip():
            target_markets: list[MarketID] = []
            for raw_m in markets.split(","):
                m = raw_m.strip()
                if m:
                    target_markets.append(container.calendars.resolve_market_id(m))
        else:
            target_markets = list(cfg.selectedMarkets)

        evaluations = container.calendars.evaluate_all(
            evaluated_at=now_utc,
            market_ids=target_markets,
            include_overnight=cfg.usIncludeOvernight,
        )
        market_summaries = [
            WidgetMarketSummary(
                marketId=ev.marketId,
                shortCode=ev.shortCode,
                status=ev.status,
                tradeDate=ev.tradeDate,
                currentPhaseEnd=ev.currentPhaseEnd,
                nextRegularOpen=ev.nextRegularOpen,
                earlyClose=ev.earlyClose,
                calendarStale=ev.calendarStale,
            )
            for ev in evaluations
        ]

        if instruments is not None:
            inst_ids = [s.strip() for s in instruments.split(",") if s.strip()]
        else:
            # Keep default widget snapshot compact (<= 10 symbols) and well under 64KB.
            combined = list(dict.fromkeys([*cfg.complicationStocks[:2], *cfg.indexList[:5], *cfg.watchlist[:5]]))
            inst_ids = combined[:10]

        batch = await container.quotes.get_quotes_batch(inst_ids, now_utc=now_utc)
        quote_summaries = [
            WidgetQuoteSummary(
                instrumentID=q.instrumentID,
                displayName=q.displayName,
                price=q.price,
                currency=q.currency,
                changePercent=q.changePercent,
                quality=q.quality,
                sourceTimestamp=q.sourceTimestamp,
                delaySeconds=q.delaySeconds,
            )
            for q in batch.quotes
        ]

        snapshot = WidgetSnapshotResponse(
            generatedAt=now_utc,
            providerMode=container.settings.provider_mode,
            markets=market_summaries,
            quotes=quote_summaries,
        )
        etag = _json_etag(
            {
                "mode": snapshot.providerMode,
                "markets": [(m.marketId.value, m.status.value, m.tradeDate) for m in market_summaries],
                "quotes": [
                    (q.instrumentID, q.price, q.sourceTimestamp.isoformat(), q.quality.value)
                    for q in quote_summaries
                ],
            }
        )
        headers = {"ETag": etag, "Cache-Control": "private, max-age=30"}
        if etag_matches(request.headers.get("If-None-Match"), etag):
            return Response(status_code=304, headers=headers)
        return JSONResponse(content=snapshot.model_dump(mode="json"), headers=headers)

    @fastapi_app.get("/v1/history/{instrument_id}", response_model=HistorySeries)
    async def get_history(
        instrument_id: str,
        range_param: str = Query(default="1d", alias="range"),
        _auth: AuthContext = Depends(require_read),
    ) -> HistorySeries:
        assert container.quotes is not None
        return await container.quotes.get_history(instrument_id, range_param=range_param)

    @fastapi_app.get("/v1/config", response_model=UserConfig)
    async def get_config(
        request: Request,
        _auth: AuthContext = Depends(require_read),
    ) -> Response:
        assert container.storage is not None
        cfg, etag = container.storage.get_config()
        headers = {
            "ETag": etag,
            "X-Config-Revision": str(cfg.revision),
            "Cache-Control": "no-cache",
        }
        if etag_matches(request.headers.get("If-None-Match"), etag):
            return Response(status_code=304, headers=headers)
        return JSONResponse(content=cfg.model_dump(mode="json"), headers=headers)

    @fastapi_app.put("/v1/config", response_model=UserConfig)
    async def put_config(
        body: UserConfig,
        request: Request,
        _auth: AuthContext = Depends(require_write),
    ) -> Response:
        assert container.storage is not None
        if_match = request.headers.get("If-Match")
        updated_cfg, new_etag = container.storage.update_config(body, if_match=if_match)
        headers = {
            "ETag": new_etag,
            "X-Config-Revision": str(updated_cfg.revision),
        }
        return JSONResponse(content=updated_cfg.model_dump(mode="json"), headers=headers)

    @fastapi_app.get("/v1/events/economic", response_model=EconomicEventsResponse)
    async def get_economic_events(
        market: str | None = Query(default=None),
        from_date: str | None = Query(default=None, alias="from"),
        to_date: str | None = Query(default=None, alias="to"),
        _auth: AuthContext = Depends(require_read),
    ) -> EconomicEventsResponse:
        assert container.calendars is not None
        events = list(container.economic_events)

        if market and market.strip():
            market_id = container.calendars.resolve_market_id(market)
            events = [ev for ev in events if ev.marketId == market_id]

        parsed_from: str | None = None
        parsed_to: str | None = None
        if from_date is not None:
            try:
                parsed_from = parse_local_date(from_date.strip()).isoformat()
            except ValueError as exc:
                raise AppError(400, "INVALID_DATE", f"Invalid 'from' date: {from_date}") from exc
        if to_date is not None:
            try:
                parsed_to = parse_local_date(to_date.strip()).isoformat()
            except ValueError as exc:
                raise AppError(400, "INVALID_DATE", f"Invalid 'to' date: {to_date}") from exc
        if parsed_from and parsed_to and parsed_from > parsed_to:
            raise AppError(400, "INVALID_DATE_RANGE", "'from' date must not exceed 'to' date")

        if parsed_from or parsed_to:
            events = [
                ev
                for ev in events
                if (parsed_from is None or ev.scheduledLocalTime[:10] >= parsed_from)
                and (parsed_to is None or ev.scheduledLocalTime[:10] <= parsed_to)
            ]

        return EconomicEventsResponse(
            schemaVersion=1,
            disclaimer="静态可审计框架示例数据，仅标注官方日程来源与当地时间，不提供任何数值或涨跌预测。",
            events=events,
        )

    return fastapi_app


app = create_app()
