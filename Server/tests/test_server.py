"""Comprehensive TestClient verification suite for MarketWrist Server API v1."""

from __future__ import annotations

import datetime as dt
import hashlib
import io
import json
import logging
import math
import sys
from pathlib import Path
from typing import Any

import httpx
import pytest
from fastapi.testclient import TestClient

SERVER_DIR = Path(__file__).resolve().parents[1]
REPO_ROOT = SERVER_DIR.parent
if str(SERVER_DIR) not in sys.path:
    sys.path.insert(0, str(SERVER_DIR))

from app.calendars import compute_canonical_sha256  # noqa: E402
from app.config import SecretRedactingFilter, Settings  # noqa: E402
from app.main import create_app  # noqa: E402
from app.rate_limit import SlidingWindowRateLimiter  # noqa: E402

READ_TOKEN = "mw_test_read_token_abcdef123456"
WRITE_TOKEN = "mw_test_write_token_xyz987654"
TD_KEY = "td_secret_api_key_999"
FH_KEY = "fh_secret_api_key_888"


def _make_settings(
    tmp_path: Path,
    *,
    read_token: str | None = READ_TOKEN,
    write_token: str | None = WRITE_TOKEN,
    allow_unauthenticated_dev: bool = False,
    provider_mode: str = "clock_only",
    twelvedata_api_key: str | None = None,
    finnhub_api_key: str | None = None,
    rate_limit_per_min: int = 120,
    max_batch_size: int = 30,
    quote_cache_ttl_seconds: int = 30,
) -> Settings:
    return Settings(
        read_token=read_token,
        write_token=write_token,
        allow_unauthenticated_dev=allow_unauthenticated_dev,
        data_dir=tmp_path / "data",
        calendars_dir=REPO_ROOT / "Resources" / "Calendars",
        provider_mode=provider_mode,  # type: ignore[arg-type]
        twelvedata_api_key=twelvedata_api_key,
        finnhub_api_key=finnhub_api_key,
        rate_limit_per_min=rate_limit_per_min,
        max_batch_size=max_batch_size,
        log_level="INFO",
        quote_cache_ttl_seconds=quote_cache_ttl_seconds,
        http_timeout_seconds=5.0,
    )


def _auth_header(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


def _assert_error_shape(
    payload: dict[str, Any],
    *,
    expected_code: str | None = None,
    expect_retry_after: bool = False,
) -> None:
    assert set(["code", "message", "retryAfter", "requestId"]).issubset(payload.keys())
    assert isinstance(payload["code"], str) and payload["code"]
    assert isinstance(payload["message"], str) and payload["message"]
    assert isinstance(payload["requestId"], str) and payload["requestId"]
    if expected_code is not None:
        assert payload["code"] == expected_code
    if expect_retry_after:
        assert isinstance(payload["retryAfter"], (int, float))
        assert payload["retryAfter"] > 0


# 1. /healthz & Secret Safety
def test_healthz_unauthenticated_and_secret_free(tmp_path: Path) -> None:
    settings = _make_settings(
        tmp_path,
        provider_mode="twelvedata",
        twelvedata_api_key=TD_KEY,
        finnhub_api_key=FH_KEY,
    )
    app = create_app(settings)
    with TestClient(app) as client:
        resp = client.get("/healthz")
        assert resp.status_code == 200
        assert "X-Request-ID" in resp.headers
        body = resp.json()
        assert body == {
            "status": "ok",
            "version": "1.0.0",
            "providerMode": "twelvedata",
            "calendarsLoaded": 5,
        }
        serialized = json.dumps(body)
        for secret in (READ_TOKEN, WRITE_TOKEN, TD_KEY, FH_KEY, str(tmp_path)):
            assert secret not in serialized

    # Verify logging filter and Settings repr never leak secrets
    assert TD_KEY not in repr(settings)
    assert READ_TOKEN not in repr(settings)
    filt = SecretRedactingFilter([READ_TOKEN, WRITE_TOKEN, TD_KEY, FH_KEY])
    stream = io.StringIO()
    handler = logging.StreamHandler(stream)
    handler.addFilter(filt)
    test_logger = logging.getLogger("marketwrist.secret_test")
    test_logger.setLevel(logging.INFO)
    test_logger.addHandler(handler)
    try:
        test_logger.info(
            "Calling https://api.twelvedata.com/quote?symbol=AAPL&apikey=%s Authorization: Bearer %s",
            TD_KEY,
            WRITE_TOKEN,
        )
        logged = stream.getvalue()
        assert TD_KEY not in logged
        assert WRITE_TOKEN not in logged
        assert "[REDACTED]" in logged
    finally:
        test_logger.removeHandler(handler)


# 2. Auth: 401 / 403 Dual-Scope Isolation & Dev Mode Guard
def test_auth_read_write_scope_isolation_and_dev_guard(tmp_path: Path) -> None:
    # Default: no tokens & allow_unauthenticated_dev=False -> fail closed (401 on /v1/*)
    locked_app = create_app(
        _make_settings(tmp_path / "locked", read_token=None, write_token=None, allow_unauthenticated_dev=False)
    )
    with TestClient(locked_app) as client:
        assert client.get("/healthz").status_code == 200
        r = client.get("/v1/markets")
        assert r.status_code == 401
        _assert_error_shape(r.json(), expected_code="UNAUTHORIZED")

    # Explicit dev opt-in allows local unauthenticated requests when no tokens configured
    dev_app = create_app(
        _make_settings(tmp_path / "dev", read_token=None, write_token=None, allow_unauthenticated_dev=True)
    )
    with TestClient(dev_app) as client:
        assert client.get("/v1/markets").status_code == 200

    # Configured read + write tokens
    app = create_app(_make_settings(tmp_path / "auth"))
    with TestClient(app) as client:
        # Missing / invalid token -> 401
        r_missing = client.get("/v1/markets")
        assert r_missing.status_code == 401
        _assert_error_shape(r_missing.json(), expected_code="UNAUTHORIZED")

        r_bad = client.get("/v1/markets", headers=_auth_header("wrong-token"))
        assert r_bad.status_code == 401
        _assert_error_shape(r_bad.json(), expected_code="UNAUTHORIZED")

        r_bad_write = client.put("/v1/config", json={}, headers=_auth_header("wrong-token"))
        assert r_bad_write.status_code == 401

        # Read token succeeds on GET + POST /v1/quotes/batch, returns 403 on PUT /v1/config
        assert client.get("/v1/markets", headers=_auth_header(READ_TOKEN)).status_code == 200
        assert (
            client.post(
                "/v1/quotes/batch",
                json={"instruments": ["XNAS:STOCK:AAPL"]},
                headers=_auth_header(READ_TOKEN),
            ).status_code
            == 200
        )

        cfg_payload = client.get("/v1/config", headers=_auth_header(READ_TOKEN)).json()
        r_forbidden = client.put("/v1/config", json=cfg_payload, headers=_auth_header(READ_TOKEN))
        assert r_forbidden.status_code == 403
        _assert_error_shape(r_forbidden.json(), expected_code="FORBIDDEN")

        # Write token has both read and write permissions
        assert client.get("/v1/markets", headers=_auth_header(WRITE_TOKEN)).status_code == 200
        r_ok_write = client.put("/v1/config", json=cfg_payload, headers=_auth_header(WRITE_TOKEN))
        assert r_ok_write.status_code == 200
        assert r_ok_write.json()["revision"] == 2


# 3. /v1/markets & /v1/calendars/{market}: Schedule Rules, Filtering, ETag 304, X-Calendar-SHA256
def test_markets_and_calendars_evaluation_filter_and_etag(tmp_path: Path) -> None:
    app = create_app(_make_settings(tmp_path))
    with TestClient(app) as client:
        # Beijing Saturday 2026-12-12 03:00 CST = NY Friday 2026-12-11 14:00 EST (REGULAR)
        r_us_fri = client.get(
            "/v1/markets",
            params={"at": "2026-12-12T03:00:00+08:00"},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_us_fri.status_code == 200
        by_id = {m["marketId"]: m for m in r_us_fri.json()["markets"]}
        assert by_id["XNAS"]["status"] == "REGULAR"
        assert by_id["XNAS"]["tradeDate"] == "2026-12-11"
        assert by_id["XSHG"]["status"] == "CLOSED_WEEKEND"

        # US Summer EDT (July) vs Winter EST (Dec) open times in UTC
        r_summer = client.get(
            "/v1/markets",
            params={"at": "2026-07-06T13:30:00Z"},
            headers=_auth_header(READ_TOKEN),
        )
        us_sum = {m["marketId"]: m for m in r_summer.json()["markets"]}["XNAS"]
        assert us_sum["status"] == "REGULAR"
        assert us_sum["finalRegularClose"] == "2026-07-06T20:00:00Z"

        r_winter = client.get(
            "/v1/markets",
            params={"at": "2026-12-07T14:30:00Z"},
            headers=_auth_header(READ_TOKEN),
        )
        us_win = {m["marketId"]: m for m in r_winter.json()["markets"]}["XNAS"]
        assert us_win["status"] == "REGULAR"
        assert us_win["finalRegularClose"] == "2026-12-07T21:00:00Z"

        # US early close 2026-11-27 12:30 EST & HKEX CAS 2026-12-07 16:05 HKT
        r_early = client.get(
            "/v1/markets",
            params={"at": "2026-11-27T17:30:00Z"},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_early.status_code == 200
        us_early = {m["marketId"]: m for m in r_early.json()["markets"]}["XNAS"]
        assert us_early["status"] == "REGULAR"
        assert us_early["earlyClose"] is True
        assert us_early["finalRegularClose"] == "2026-11-27T18:00:00Z"

        r_hk_cas = client.get(
            "/v1/markets",
            params={"at": "2026-12-07T16:05:00+08:00"},
            headers=_auth_header(READ_TOKEN),
        )
        hk = {m["marketId"]: m for m in r_hk_cas.json()["markets"]}["XHKG"]
        assert hk["status"] == "CLOSING_AUCTION"
        assert hk["currentSession"]["randomCloseWindow"] == {
            "earliestEnd": "2026-12-07T08:08:00Z",
            "latestEnd": "2026-12-07T08:10:00Z",
        }

        # KRX CSAT 2026-11-19 09:30 KST (delayed open at 10:00 KST)
        r_kr_csat = client.get(
            "/v1/markets",
            params={"at": "2026-11-19T09:30:00+09:00"},
            headers=_auth_header(READ_TOKEN),
        )
        kr = {m["marketId"]: m for m in r_kr_csat.json()["markets"]}["XKRX"]
        assert kr["status"] == "CLOSED"
        assert kr["specialSchedule"] is True
        assert kr["nextRegularOpen"] == "2026-11-19T01:00:00Z"

        # A-share adjusted weekend closed 2026-10-10 Saturday
        r_cn_adj = client.get(
            "/v1/markets",
            params={"at": "2026-10-10T10:00:00+08:00"},
            headers=_auth_header(READ_TOKEN),
        )
        cn = {m["marketId"]: m for m in r_cn_adj.json()["markets"]}["XSHG"]
        assert cn["status"] == "CLOSED_WEEKEND"
        assert cn["specialSchedule"] is True

        # Beyond coverageEnd -> stale & UNKNOWN
        r_stale = client.get(
            "/v1/markets",
            params={"at": "2028-01-05T10:00:00Z"},
            headers=_auth_header(READ_TOKEN),
        )
        for m in r_stale.json()["markets"]:
            assert m["calendarStale"] is True
            assert m["status"] == "UNKNOWN"

        # /v1/calendars/{market} ETag + 304 + X-Calendar-SHA256 + from/to filter
        r_cal = client.get("/v1/calendars/XNAS", headers=_auth_header(READ_TOKEN))
        assert r_cal.status_code == 200
        cal_json = r_cal.json()
        etag = r_cal.headers["ETag"]
        sha_hdr = r_cal.headers["X-Calendar-SHA256"]
        assert sha_hdr == cal_json["sha256"]
        assert sha_hdr == compute_canonical_sha256(cal_json)

        r_304 = client.get(
            "/v1/calendars/XNAS",
            headers={**_auth_header(READ_TOKEN), "If-None-Match": etag},
        )
        assert r_304.status_code == 304
        assert r_304.headers["X-Calendar-SHA256"] == sha_hdr

        r_filtered = client.get(
            "/v1/calendars/XNAS",
            params={"from": "2026-11-01", "to": "2026-12-31"},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_filtered.status_code == 200
        filtered_json = r_filtered.json()
        dates = [o["date"] for o in filtered_json["dailyOverrides"]]
        assert dates == ["2026-11-26", "2026-11-27", "2026-12-24", "2026-12-25"]
        assert r_filtered.headers["X-Calendar-SHA256"] == filtered_json["sha256"]
        assert r_filtered.headers["X-Calendar-SHA256"] == compute_canonical_sha256(filtered_json)

        # Invalid date range & unknown market
        assert (
            client.get(
                "/v1/calendars/XNAS",
                params={"from": "2026-12-31", "to": "2026-01-01"},
                headers=_auth_header(READ_TOKEN),
            ).status_code
            == 400
        )
        r_404 = client.get("/v1/calendars/UNKNOWN", headers=_auth_header(READ_TOKEN))
        assert r_404.status_code == 404
        _assert_error_shape(r_404.json(), expected_code="MARKET_NOT_FOUND")


# 4. /v1/instruments: Strict Disambiguation of XSHG:INDEX:000001 vs XSHE:STOCK:000001
def test_instruments_disambiguates_same_symbol_different_exchanges(tmp_path: Path) -> None:
    app = create_app(_make_settings(tmp_path))
    with TestClient(app) as client:
        r_all = client.get(
            "/v1/instruments",
            params={"q": "000001"},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_all.status_code == 200
        items = {item["id"]: item for item in r_all.json()["instruments"]}
        assert "XSHG:INDEX:000001" in items
        assert "XSHE:STOCK:000001" in items
        assert items["XSHG:INDEX:000001"]["isIndex"] is True
        assert items["XSHG:INDEX:000001"]["venueMIC"] == "XSHG"
        assert items["XSHE:STOCK:000001"]["isIndex"] is False
        assert items["XSHE:STOCK:000001"]["venueMIC"] == "XSHE"

        r_xshe = client.get(
            "/v1/instruments",
            params={"q": "000001", "market": "XSHE"},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_xshe.status_code == 200
        xshe_ids = [item["id"] for item in r_xshe.json()["instruments"]]
        assert xshe_ids == ["XSHE:STOCK:000001"]


# 5. /v1/quotes/batch: <=30 Limit, clock_only, demo_preview, Dirty Filtering, Out-of-Order & Upstream 429
def test_quotes_batch_modes_limit_sanitization_and_429(tmp_path: Path) -> None:
    # 5a. clock_only + batch limit > 30
    clock_app = create_app(_make_settings(tmp_path / "clock", provider_mode="clock_only"))
    with TestClient(clock_app) as client:
        r_clock = client.post(
            "/v1/quotes/batch",
            json={"instruments": ["XNAS:STOCK:AAPL", "XSHG:INDEX:000001"]},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_clock.status_code == 200
        body = r_clock.json()
        assert body["quotes"] == []
        assert body["providerMode"] == "clock_only"
        assert "clock_only" in body["message"]

        too_many = [f"XNAS:STOCK:SYM{i}" for i in range(31)]
        r_over = client.post(
            "/v1/quotes/batch",
            json={"instruments": too_many},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_over.status_code == 400
        _assert_error_shape(r_over.json(), expected_code="BATCH_LIMIT_EXCEEDED")

    # 5b. demo_preview mode & ETag 304
    demo_app = create_app(_make_settings(tmp_path / "demo", provider_mode="demo_preview"))
    with TestClient(demo_app) as client:
        r_demo = client.post(
            "/v1/quotes/batch",
            json={"instruments": ["XSHG:INDEX:000001", "XSHE:STOCK:000001", "XNAS:STOCK:AAPL"]},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_demo.status_code == 200
        quotes = r_demo.json()["quotes"]
        assert len(quotes) == 3
        for q in quotes:
            assert q["quality"] == "DEMO_PREVIEW"
            assert q["provider"] == "demo-preview"
            assert q["price"] > 0
            assert q["sourceTimestamp"].endswith("Z")
        by_id = {q["instrumentID"]: q for q in quotes}
        assert by_id["XSHG:INDEX:000001"]["currency"] == "points"
        assert by_id["XSHE:STOCK:000001"]["currency"] == "CNY"

        etag = r_demo.headers["ETag"]
        r_304 = client.post(
            "/v1/quotes/batch",
            json={"instruments": ["XSHG:INDEX:000001", "XSHE:STOCK:000001", "XNAS:STOCK:AAPL"]},
            headers={**_auth_header(READ_TOKEN), "If-None-Match": etag},
        )
        assert r_304.status_code == 304

    # 5c. Mocked TwelveData: dirty payload filtering, stale-overwrite prevention & upstream 429
    now_ts = int(dt.datetime.now(dt.timezone.utc).timestamp())
    scenario = {"step": "dirty_and_valid"}

    def td_handler(request: httpx.Request) -> httpx.Response:
        if scenario["step"] == "429":
            return httpx.Response(
                429,
                headers={"Retry-After": "45"},
                json={"code": 429, "message": "Too many requests"},
            )
        if scenario["step"] == "stale_older":
            return httpx.Response(
                200,
                json={
                    "AAPL": {
                        "close": "190.00",
                        "previous_close": "240.00",
                        "currency": "USD",
                        "timestamp": now_ts - 600,  # older than existing cached quote!
                        "is_market_open": True,
                    }
                },
            )
        return httpx.Response(
            200,
            json={
                # Valid quote
                "AAPL": {
                    "close": "245.50",
                    "previous_close": "240.00",
                    "currency": "USD",
                    "high": "246.00",
                    "low": "241.00",
                    "volume": "123456",
                    "timestamp": now_ts - 10,
                    "is_market_open": True,
                },
                # Dirty NaN price
                "MSFT": {
                    "close": "NaN",
                    "previous_close": "440.00",
                    "currency": "USD",
                    "timestamp": now_ts - 10,
                },
                # Dirty negative price
                "NVDA": {
                    "close": "-15.0",
                    "previous_close": "140.00",
                    "currency": "USD",
                    "timestamp": now_ts - 10,
                },
                # Dirty missing timestamp
                "0700:HKEX": {
                    "close": "410.00",
                    "previous_close": "405.00",
                    "currency": "HKD",
                },
                # Dirty wrong currency for stock
                "600519:SS": {
                    "close": "1520.00",
                    "previous_close": "1500.00",
                    "currency": "USD",
                    "timestamp": now_ts - 10,
                },
                # Valid price but previous_close=0 must keep change/changePercent=None
                "7203:TSE": {
                    "close": "2800.0",
                    "previous_close": "0",
                    "percent_change": "9.99",
                    "currency": "JPY",
                    "timestamp": now_ts - 10,
                },
            },
        )

    td_client = httpx.AsyncClient(transport=httpx.MockTransport(td_handler))
    td_app = create_app(
        _make_settings(
            tmp_path / "td",
            provider_mode="twelvedata",
            twelvedata_api_key=TD_KEY,
            quote_cache_ttl_seconds=1,  # allow quick re-fetch in test
        ),
        http_client=td_client,
    )
    with TestClient(td_app) as client:
        r_valid = client.post(
            "/v1/quotes/batch",
            json={
                "instruments": [
                    "XNAS:STOCK:AAPL",
                    "XNAS:STOCK:MSFT",
                    "XNAS:STOCK:NVDA",
                    "XHKG:STOCK:0700.HK",
                    "XSHG:STOCK:600519",
                    "XTKS:STOCK:7203.T",
                ]
            },
            headers=_auth_header(READ_TOKEN),
        )
        assert r_valid.status_code == 200
        quotes = r_valid.json()["quotes"]
        assert [q["instrumentID"] for q in quotes] == ["XNAS:STOCK:AAPL", "XTKS:STOCK:7203.T"]
        assert quotes[0]["price"] == pytest.approx(245.50)
        assert quotes[0]["change"] == pytest.approx(5.50)
        assert quotes[1]["price"] == pytest.approx(2800.0)
        assert quotes[1]["previousRegularClose"] is None
        assert quotes[1]["change"] is None
        assert quotes[1]["changePercent"] is None

        # Expire cache TTL and return older timestamp -> must NOT overwrite newer cached 245.50
        storage = td_app.state.container.storage
        assert storage is not None
        with storage._lock:
            storage._conn.execute("UPDATE quote_cache SET cached_at_epoch = 0")

        scenario["step"] = "stale_older"
        r_older = client.post(
            "/v1/quotes/batch",
            json={"instruments": ["XNAS:STOCK:AAPL"]},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_older.status_code == 200
        assert r_older.json()["quotes"][0]["price"] == pytest.approx(245.50)

        # Upstream 429 on uncached symbol (no cached fallback) -> 429 + Retry-After + error body
        scenario["step"] = "429"
        r_429 = client.post(
            "/v1/quotes/batch",
            json={"instruments": ["XNAS:STOCK:MSFT"]},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_429.status_code == 429
        assert r_429.headers["Retry-After"] == "45"
        _assert_error_shape(r_429.json(), expected_code="UPSTREAM_RATE_LIMITED", expect_retry_after=True)
        assert r_429.json()["retryAfter"] == pytest.approx(45.0)

        # Upstream 429 on cached AAPL degrades gracefully to cached STALE/EOD snapshot
        r_cached_fallback = client.post(
            "/v1/quotes/batch",
            json={"instruments": ["XNAS:STOCK:AAPL"]},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_cached_fallback.status_code == 200
        assert r_cached_fallback.json()["quotes"][0]["price"] == pytest.approx(245.50)
        assert r_cached_fallback.json()["quotes"][0]["quality"] in ("STALE", "EOD")


# 6. /v1/snapshot/widget: Lightweight Payload << 64KB + GZip
def test_widget_snapshot_compact_under_64kb(tmp_path: Path) -> None:
    app = create_app(_make_settings(tmp_path, provider_mode="demo_preview"))
    with TestClient(app) as client:
        r = client.get("/v1/snapshot/widget", headers=_auth_header(READ_TOKEN))
        assert r.status_code == 200
        raw_bytes = r.content
        assert len(raw_bytes) < 65_536
        assert len(raw_bytes) < 16_384  # well under 64KB budget
        payload = r.json()
        assert len(payload["markets"]) == 5
        assert len(payload["quotes"]) <= 10
        assert all(q["quality"] == "DEMO_PREVIEW" for q in payload["quotes"])

        r_304 = client.get(
            "/v1/snapshot/widget",
            headers={**_auth_header(READ_TOKEN), "If-None-Match": r.headers["ETag"]},
        )
        assert r_304.status_code == 304


# 7. /v1/history/{id}?range=1d
def test_history_intraday_points_and_clock_only_empty(tmp_path: Path) -> None:
    demo_app = create_app(_make_settings(tmp_path / "demo", provider_mode="demo_preview"))
    with TestClient(demo_app) as client:
        r = client.get("/v1/history/XNAS:STOCK:AAPL?range=1d", headers=_auth_header(READ_TOKEN))
        assert r.status_code == 200
        hist = r.json()
        assert hist["instrumentID"] == "XNAS:STOCK:AAPL"
        assert hist["provider"] == "demo-preview"
        assert hist["quality"] == "DEMO_PREVIEW"
        assert len(hist["points"]) == 24
        timestamps = [p["timestamp"] for p in hist["points"]]
        assert timestamps == sorted(timestamps)
        assert all(math.isfinite(p["price"]) and p["price"] > 0 for p in hist["points"])

        # Unsupported range rejected cleanly with standard error payload
        r_bad = client.get("/v1/history/XNAS:STOCK:AAPL?range=5y", headers=_auth_header(READ_TOKEN))
        assert r_bad.status_code == 400
        _assert_error_shape(r_bad.json(), expected_code="UNSUPPORTED_RANGE")

    clock_app = create_app(_make_settings(tmp_path / "clock", provider_mode="clock_only"))
    with TestClient(clock_app) as client:
        r = client.get("/v1/history/XNAS:STOCK:AAPL?range=1d", headers=_auth_header(READ_TOKEN))
        assert r.status_code == 200
        assert r.json()["points"] == []
        assert r.json()["quality"] == "UNAVAILABLE"

    # Finnhub live mode: header auth X-Finnhub-Token (never query param) + persists intraday sample
    now_ts = int(dt.datetime.now(dt.timezone.utc).timestamp())

    def fh_handler(request: httpx.Request) -> httpx.Response:
        assert request.headers.get("X-Finnhub-Token") == FH_KEY
        assert "token=" not in str(request.url)
        return httpx.Response(
            200,
            json={
                "c": 244.25,
                "pc": 241.00,
                "d": 3.25,
                "dp": 1.3485,
                "h": 245.10,
                "l": 240.80,
                "t": now_ts - 5,
            },
        )

    fh_client = httpx.AsyncClient(transport=httpx.MockTransport(fh_handler))
    fh_app = create_app(
        _make_settings(
            tmp_path / "finnhub",
            provider_mode="finnhub",
            finnhub_api_key=FH_KEY,
        ),
        http_client=fh_client,
    )
    with TestClient(fh_app) as client:
        r_hist = client.get("/v1/history/XNAS:STOCK:AAPL?range=1d", headers=_auth_header(READ_TOKEN))
        assert r_hist.status_code == 200
        hist_json = r_hist.json()
        assert hist_json["provider"] == "finnhub"
        assert len(hist_json["points"]) == 1
        assert hist_json["points"][0]["price"] == pytest.approx(244.25)


# 8. /v1/config: ETag / If-Match Optimistic Locking & 409 Conflict
def test_config_etag_if_match_and_conflict_409(tmp_path: Path) -> None:
    settings = _make_settings(tmp_path)
    app = create_app(settings)
    with TestClient(app) as client:
        r_get = client.get("/v1/config", headers=_auth_header(READ_TOKEN))
        assert r_get.status_code == 200
        etag_v1 = r_get.headers["ETag"]
        assert r_get.headers["X-Config-Revision"] == "1"
        cfg = r_get.json()
        assert cfg["revision"] == 1

        # ETag 304 on GET
        r_304 = client.get(
            "/v1/config",
            headers={**_auth_header(READ_TOKEN), "If-None-Match": etag_v1},
        )
        assert r_304.status_code == 304

        # Update with valid If-Match -> revision advances to 2
        cfg["pinnedMarket"] = "XNAS"
        cfg["showSeconds"] = True
        r_put = client.put(
            "/v1/config",
            json=cfg,
            headers={**_auth_header(WRITE_TOKEN), "If-Match": etag_v1},
        )
        assert r_put.status_code == 200
        etag_v2 = r_put.headers["ETag"]
        assert r_put.headers["X-Config-Revision"] == "2"
        assert r_put.json()["revision"] == 2
        assert r_put.json()["pinnedMarket"] == "XNAS"
        assert etag_v2 != etag_v1

        # Stale If-Match -> 409 Conflict carrying current revision
        cfg["showSeconds"] = False
        r_conflict = client.put(
            "/v1/config",
            json=cfg,
            headers={**_auth_header(WRITE_TOKEN), "If-Match": etag_v1},
        )
        assert r_conflict.status_code == 409
        assert r_conflict.headers["ETag"] == etag_v2
        assert r_conflict.headers["X-Config-Revision"] == "2"
        err = r_conflict.json()
        _assert_error_shape(err, expected_code="CONFIG_CONFLICT")
        assert err["currentRevision"] == 2
        assert "2" in err["message"]

        # Stale body revision without If-Match -> 409 Conflict
        r_rev_conflict = client.put(
            "/v1/config",
            json=cfg,  # still revision=1 while server is at revision=2
            headers=_auth_header(WRITE_TOKEN),
        )
        assert r_rev_conflict.status_code == 409
        assert r_rev_conflict.json()["currentRevision"] == 2

    # Re-open SQLite DB in new app instance to confirm persistence & WAL integrity
    app2 = create_app(settings)
    with TestClient(app2) as client2:
        r_persisted = client2.get("/v1/config", headers=_auth_header(READ_TOKEN))
        assert r_persisted.status_code == 200
        assert r_persisted.json()["revision"] == 2
        assert r_persisted.json()["pinnedMarket"] == "XNAS"


# 9. /v1/events/economic: P2 Static Auditable Economic Calendar Framework
def test_economic_events_format_and_filtering(tmp_path: Path) -> None:
    app = create_app(_make_settings(tmp_path))
    with TestClient(app) as client:
        r = client.get("/v1/events/economic", headers=_auth_header(READ_TOKEN))
        assert r.status_code == 200
        body = r.json()
        assert body["schemaVersion"] == 1
        assert "不提供" in body["disclaimer"]
        assert len(body["events"]) >= 5
        for ev in body["events"]:
            assert ev["isExampleStatic"] is True
            assert ev["source"]
            assert ev["scheduledLocalTime"]
            assert ev["timezone"]
            assert ev["scheduledAtUtc"].endswith("Z")

        r_us = client.get(
            "/v1/events/economic",
            params={"market": "XNAS"},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_us.status_code == 200
        assert all(ev["marketId"] == "XNAS" for ev in r_us.json()["events"])


# 10. Rate Limit -> 429 + Retry-After + Standard Error Body + GZip
def test_rate_limit_triggers_429_and_gzip_works(tmp_path: Path) -> None:
    now_holder = {"t": 1000.0}
    limiter = SlidingWindowRateLimiter(
        limit_per_min=3,
        window_seconds=60.0,
        clock=lambda: now_holder["t"],
    )
    app = create_app(_make_settings(tmp_path, rate_limit_per_min=3), rate_limiter=limiter)
    with TestClient(app) as client:
        for _ in range(3):
            ok = client.get("/v1/markets", headers=_auth_header(READ_TOKEN))
            assert ok.status_code == 200
            # Verify response > 500 bytes was transparently handled with gzip
            assert ok.headers.get("content-encoding") == "gzip"

        now_holder["t"] = 1010.0
        blocked = client.get("/v1/markets", headers=_auth_header(READ_TOKEN))
        assert blocked.status_code == 429
        assert int(blocked.headers["Retry-After"]) >= 50
        _assert_error_shape(blocked.json(), expected_code="RATE_LIMITED", expect_retry_after=True)
        assert blocked.json()["retryAfter"] == pytest.approx(50.0)

        # Healthz remains reachable even while /v1/* is rate-limited
        assert client.get("/healthz").status_code == 200

        # Window expires after 60s
        now_holder["t"] = 1061.0
        ok_after = client.get(
            "/v1/markets",
            headers={**_auth_header(READ_TOKEN), "X-Request-ID": "client-req-42"},
        )
        assert ok_after.status_code == 200
        assert ok_after.headers["X-Request-ID"] == "client-req-42"

        # Invalid batch instrument ID returns 400 with unified error structure
        bad_id = client.post(
            "/v1/quotes/batch",
            json={"instruments": ["BAD_FORMAT"]},
            headers=_auth_header(READ_TOKEN),
        )
        assert bad_id.status_code == 400
        _assert_error_shape(bad_id.json(), expected_code="INVALID_INSTRUMENT_ID")


def test_settings_from_env_auto_locates_calendars(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    monkeypatch.setenv("MW_READ_TOKEN", "r_tok")
    monkeypatch.setenv("MW_WRITE_TOKEN", "w_tok")
    monkeypatch.setenv("MW_DATA_DIR", str(tmp_path / "env_data"))
    monkeypatch.delenv("MW_CALENDARS_DIR", raising=False)
    monkeypatch.setenv("MW_PROVIDER_MODE", "demo_preview")
    monkeypatch.setenv("MW_RATE_LIMIT_PER_MIN", "90")
    monkeypatch.setenv("MW_MAX_BATCH_SIZE", "25")

    loaded = Settings.from_env()
    assert loaded.read_token == "r_tok"
    assert loaded.write_token == "w_tok"
    assert loaded.provider_mode == "demo_preview"
    assert loaded.rate_limit_per_min == 90
    assert loaded.max_batch_size == 25
    assert (loaded.calendars_dir / "XNAS.json").is_file()


def test_nasdaq_23_5_overnight_pause_and_start_time() -> None:
    from app.calendars import CalendarService, evaluate_market
    from app.models import MarketID, MarketStatus, SessionType

    svc = CalendarService(REPO_ROOT / "Resources" / "Calendars")
    xnas = svc.get_calendar(MarketID.XNAS)

    # Winter UTC+8 09:30 (2026-12-08) == 2026-12-07 20:30 EST -> mandatory 20:00-21:00 ET pause
    pause_dt = dt.datetime(2026, 12, 8, 1, 30, tzinfo=dt.timezone.utc)
    pause_eval = evaluate_market(xnas, evaluated_at=pause_dt, include_overnight=True)
    assert pause_eval.status == MarketStatus.CLOSED
    assert pause_eval.nextSession is not None
    assert pause_eval.nextSession.type == SessionType.OVERNIGHT
    assert pause_eval.nextSession.start == dt.datetime(2026, 12, 8, 2, 0, tzinfo=dt.timezone.utc)
    assert pause_eval.currentPhaseEnd == dt.datetime(2026, 12, 8, 2, 0, tzinfo=dt.timezone.utc)
    assert pause_eval.phaseProgress == pytest.approx(0.5, abs=0.001)

    # Winter UTC+8 10:00 (2026-12-08) == 2026-12-07 21:00 EST -> overnight session starts
    open_dt = dt.datetime(2026, 12, 8, 2, 0, tzinfo=dt.timezone.utc)
    open_eval = evaluate_market(xnas, evaluated_at=open_dt, include_overnight=True)
    assert open_eval.status == MarketStatus.OVERNIGHT
    assert open_eval.tradeDate == "2026-12-08"
    assert open_eval.currentPhaseEnd == dt.datetime(2026, 12, 8, 9, 0, tzinfo=dt.timezone.utc)


def test_config_preserves_v1_2_complication_and_overnight_fields(tmp_path: Path) -> None:
    settings = _make_settings(tmp_path, provider_mode="demo_preview")
    app = create_app(settings)
    with TestClient(app) as client:
        r_get = client.get("/v1/config", headers=_auth_header(READ_TOKEN))
        assert r_get.status_code == 200
        etag = r_get.headers["ETag"]
        cfg = r_get.json()

        cfg.update(
            {
                "usIncludeOvernight": False,
                "complicationMarket": "XHKG",
                "complicationStockCount": 1,
                "complicationStocks": ["XHKG:STOCK:0700.HK", "XSHG:STOCK:600519"],
                "complicationChangeFormat": "BOTH",
                "complicationShowExchangeTime": False,
                "complicationStyle": "SPLIT_CLOCK_STOCKS",
            }
        )
        r_put = client.put(
            "/v1/config",
            json=cfg,
            headers={**_auth_header(WRITE_TOKEN), "If-Match": etag},
        )
        assert r_put.status_code == 200
        saved = r_put.json()
        etag2 = r_put.headers["ETag"]
        assert saved["usIncludeOvernight"] is False
        assert saved["complicationMarket"] == "XHKG"
        assert saved["complicationStockCount"] == 1
        assert saved["complicationStocks"] == ["XHKG:STOCK:0700.HK", "XSHG:STOCK:600519"]
        assert saved["complicationChangeFormat"] == "BOTH"
        assert saved["complicationShowExchangeTime"] is False
        assert saved["complicationStyle"] == "SPLIT_CLOCK_STOCKS"

        # Clamp complicationStockCount bounds (99 -> 2)
        saved["complicationStockCount"] = 99
        r_clamp = client.put(
            "/v1/config",
            json=saved,
            headers={**_auth_header(WRITE_TOKEN), "If-Match": etag2},
        )
        assert r_clamp.status_code == 200
        assert r_clamp.json()["complicationStockCount"] == 2
        etag3 = r_clamp.headers["ETag"]

        # Reject invalid InstrumentID in complicationStocks with 422 VALIDATION_ERROR
        bad_cfg = dict(r_clamp.json())
        bad_cfg["complicationStocks"] = ["INVALID_ID"]
        r_bad = client.put(
            "/v1/config",
            json=bad_cfg,
            headers={**_auth_header(WRITE_TOKEN), "If-Match": etag3},
        )
        assert r_bad.status_code == 422
        _assert_error_shape(r_bad.json(), expected_code="VALIDATION_ERROR")

        # Verify /v1/markets?include_overnight=true exposes 20:00-21:00 ET pause & 21:00 ET overnight
        r_pause = client.get(
            "/v1/markets",
            params={"at": "2026-12-08T01:30:00Z", "include_overnight": "true"},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_pause.status_code == 200
        xnas_pause = next(m for m in r_pause.json()["markets"] if m["marketId"] == "XNAS")
        assert xnas_pause["status"] == "CLOSED"
        assert xnas_pause["nextSession"]["type"] == "OVERNIGHT"

        r_overnight = client.get(
            "/v1/markets",
            params={"at": "2026-12-08T02:00:00Z", "include_overnight": "true"},
            headers=_auth_header(READ_TOKEN),
        )
        assert r_overnight.status_code == 200
        xnas_overnight = next(m for m in r_overnight.json()["markets"] if m["marketId"] == "XNAS")
        assert xnas_overnight["status"] == "OVERNIGHT"

        # Verify /v1/snapshot/widget includes configured complicationStocks
        r_widget = client.get("/v1/snapshot/widget", headers=_auth_header(READ_TOKEN))
        assert r_widget.status_code == 200
        quote_ids = [q["instrumentID"] for q in r_widget.json()["quotes"]]
        assert "XHKG:STOCK:0700.HK" in quote_ids
        assert "XSHG:STOCK:600519" in quote_ids

    # Verify SQLite persistence across app restarts
    app2 = create_app(settings)
    with TestClient(app2) as client2:
        r_reload = client2.get("/v1/config", headers=_auth_header(READ_TOKEN))
        assert r_reload.status_code == 200
        reloaded = r_reload.json()
        assert reloaded["usIncludeOvernight"] is False
        assert reloaded["complicationMarket"] == "XHKG"
        assert reloaded["complicationStockCount"] == 2
        assert reloaded["complicationStocks"] == ["XHKG:STOCK:0700.HK", "XSHG:STOCK:600519"]
        assert reloaded["complicationChangeFormat"] == "BOTH"
        assert reloaded["complicationShowExchangeTime"] is False
        assert reloaded["complicationStyle"] == "SPLIT_CLOCK_STOCKS"
