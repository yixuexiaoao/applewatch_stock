"""SQLite WAL storage for config optimistic locking, quote cache, and intraday history."""

from __future__ import annotations

import datetime as dt
import hashlib
import json
import sqlite3
import threading
import time
from pathlib import Path

from .models import (
    AppError,
    HistorySeries,
    IntradayPoint,
    QuoteQuality,
    QuoteSnapshot,
    UserConfig,
)


def _compute_config_etag(revision: int, payload_json: str) -> str:
    digest = hashlib.sha256(payload_json.encode("utf-8")).hexdigest()[:16]
    return f'"cfg-v{revision}-{digest}"'


def _normalize_etag_token(raw: str) -> str:
    token = raw.strip()
    if token.startswith("W/"):
        token = token[2:].strip()
    if len(token) >= 2 and token.startswith('"') and token.endswith('"'):
        token = token[1:-1]
    return token


def etag_matches(header_value: str | None, current_etag: str) -> bool:
    """Check whether an HTTP If-None-Match or If-Match header matches current_etag."""
    if not header_value:
        return False
    current_norm = _normalize_etag_token(current_etag)
    for part in header_value.split(","):
        candidate = part.strip()
        if not candidate:
            continue
        if candidate == "*":
            return True
        if _normalize_etag_token(candidate) == current_norm:
            return True
    return False


def _parse_iso_utc(raw: str) -> dt.datetime:
    value = raw.strip()
    if value.endswith("Z"):
        value = value[:-1] + "+00:00"
    parsed = dt.datetime.fromisoformat(value)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=dt.timezone.utc)
    return parsed.astimezone(dt.timezone.utc)


def _format_iso_utc(value: dt.datetime) -> str:
    utc_val = value.astimezone(dt.timezone.utc) if value.tzinfo else value.replace(tzinfo=dt.timezone.utc)
    return utc_val.isoformat().replace("+00:00", "Z")


class SQLiteStorage:
    """Thread-safe SQLite storage with WAL mode and atomic config revision locking."""

    def __init__(self, db_path: Path) -> None:
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(
            str(self.db_path),
            check_same_thread=False,
            isolation_level=None,  # Explicit BEGIN IMMEDIATE / COMMIT control.
        )
        self._conn.row_factory = sqlite3.Row
        self._init_db()

    def _init_db(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA journal_mode=WAL;")
            self._conn.execute("PRAGMA synchronous=NORMAL;")
            self._conn.execute("PRAGMA foreign_keys=ON;")
            self._conn.execute("PRAGMA busy_timeout=5000;")

            self._conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS config_state (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    schema_version INTEGER NOT NULL,
                    revision INTEGER NOT NULL,
                    etag TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    payload_json TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS quote_cache (
                    instrument_id TEXT PRIMARY KEY,
                    provider TEXT NOT NULL,
                    quality TEXT NOT NULL,
                    source_timestamp TEXT NOT NULL,
                    received_at TEXT NOT NULL,
                    cached_at_epoch REAL NOT NULL,
                    payload_json TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS intraday_history (
                    instrument_id TEXT NOT NULL,
                    trade_date TEXT NOT NULL,
                    timestamp_iso TEXT NOT NULL,
                    timestamp_epoch REAL NOT NULL,
                    price REAL NOT NULL,
                    currency TEXT NOT NULL,
                    previous_regular_close REAL,
                    provider TEXT NOT NULL,
                    quality TEXT NOT NULL,
                    delay_seconds INTEGER,
                    PRIMARY KEY (instrument_id, timestamp_iso)
                );

                CREATE INDEX IF NOT EXISTS idx_intraday_lookup
                    ON intraday_history (instrument_id, timestamp_epoch);
                """
            )

            # Seed default config if missing.
            row = self._conn.execute("SELECT id FROM config_state WHERE id = 1").fetchone()
            if row is None:
                default_cfg = UserConfig(
                    schemaVersion=1,
                    revision=1,
                    originDevice="server",
                    updatedAt=dt.datetime.now(dt.timezone.utc).replace(microsecond=0),
                )
                payload_json = default_cfg.model_dump_json()
                etag = _compute_config_etag(default_cfg.revision, payload_json)
                self._conn.execute(
                    """
                    INSERT INTO config_state (id, schema_version, revision, etag, updated_at, payload_json)
                    VALUES (1, ?, ?, ?, ?, ?)
                    """,
                    (
                        default_cfg.schemaVersion,
                        default_cfg.revision,
                        etag,
                        _format_iso_utc(default_cfg.updatedAt),
                        payload_json,
                    ),
                )

    def close(self) -> None:
        with self._lock:
            self._conn.close()

    def get_config(self) -> tuple[UserConfig, str]:
        with self._lock:
            row = self._conn.execute(
                "SELECT payload_json, etag FROM config_state WHERE id = 1"
            ).fetchone()
            if row is None:
                raise RuntimeError("config_state row missing")
            cfg = UserConfig.model_validate_json(row["payload_json"])
            return cfg, str(row["etag"])

    def update_config(
        self,
        incoming: UserConfig,
        if_match: str | None = None,
    ) -> tuple[UserConfig, str]:
        """Atomically update config_state enforcing If-Match / revision optimistic locking."""
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                row = self._conn.execute(
                    "SELECT revision, etag, payload_json FROM config_state WHERE id = 1"
                ).fetchone()
                if row is None:
                    raise RuntimeError("config_state row missing")

                current_rev = int(row["revision"])
                current_etag = str(row["etag"])

                if if_match is not None:
                    if not etag_matches(if_match, current_etag):
                        raise AppError(
                            status_code=409,
                            code="CONFIG_CONFLICT",
                            message=f"Configuration conflict: current revision is {current_rev}",
                            headers={
                                "ETag": current_etag,
                                "X-Config-Revision": str(current_rev),
                            },
                            current_revision=current_rev,
                            current_etag=current_etag,
                        )
                elif incoming.revision != current_rev:
                    raise AppError(
                        status_code=409,
                        code="CONFIG_CONFLICT",
                        message=f"Configuration revision conflict: expected {current_rev}, got {incoming.revision}",
                        headers={
                            "ETag": current_etag,
                            "X-Config-Revision": str(current_rev),
                        },
                        current_revision=current_rev,
                        current_etag=current_etag,
                    )

                new_rev = current_rev + 1
                now_utc = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
                updated_cfg = incoming.model_copy(
                    update={
                        "schemaVersion": 1,
                        "revision": new_rev,
                        "updatedAt": now_utc,
                    }
                )
                payload_json = updated_cfg.model_dump_json()
                new_etag = _compute_config_etag(new_rev, payload_json)

                self._conn.execute(
                    """
                    UPDATE config_state
                    SET schema_version = ?, revision = ?, etag = ?, updated_at = ?, payload_json = ?
                    WHERE id = 1
                    """,
                    (
                        updated_cfg.schemaVersion,
                        new_rev,
                        new_etag,
                        _format_iso_utc(now_utc),
                        payload_json,
                    ),
                )
                self._conn.execute("COMMIT")
                return updated_cfg, new_etag
            except Exception:
                try:
                    self._conn.execute("ROLLBACK")
                except sqlite3.Error:
                    pass
                raise

    def get_cached_quote(self, instrument_id: str) -> tuple[QuoteSnapshot, float] | None:
        with self._lock:
            row = self._conn.execute(
                "SELECT payload_json, cached_at_epoch FROM quote_cache WHERE instrument_id = ?",
                (instrument_id,),
            ).fetchone()
            if row is None:
                return None
            snap = QuoteSnapshot.model_validate_json(row["payload_json"])
            return snap, float(row["cached_at_epoch"])

    def get_cached_quotes(self, instrument_ids: list[str]) -> dict[str, tuple[QuoteSnapshot, float]]:
        if not instrument_ids:
            return {}
        placeholders = ",".join("?" for _ in instrument_ids)
        with self._lock:
            rows = self._conn.execute(
                f"SELECT instrument_id, payload_json, cached_at_epoch FROM quote_cache WHERE instrument_id IN ({placeholders})",
                instrument_ids,
            ).fetchall()
            result: dict[str, tuple[QuoteSnapshot, float]] = {}
            for row in rows:
                snap = QuoteSnapshot.model_validate_json(row["payload_json"])
                result[str(row["instrument_id"])] = (snap, float(row["cached_at_epoch"]))
            return result

    def upsert_quote(self, snapshot: QuoteSnapshot, cached_at_epoch: float | None = None) -> bool:
        """Persist snapshot unless an existing cached quote has a newer sourceTimestamp."""
        now_epoch = cached_at_epoch if cached_at_epoch is not None else time.time()
        incoming_source = snapshot.sourceTimestamp.astimezone(dt.timezone.utc)
        incoming_received = snapshot.receivedAt.astimezone(dt.timezone.utc)

        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                existing = self._conn.execute(
                    "SELECT source_timestamp FROM quote_cache WHERE instrument_id = ?",
                    (snapshot.instrumentID,),
                ).fetchone()
                if existing is not None:
                    existing_source = _parse_iso_utc(str(existing["source_timestamp"]))
                    if incoming_source < existing_source or incoming_received < existing_source:
                        self._conn.execute("ROLLBACK")
                        return False

                payload_json = snapshot.model_dump_json()
                self._conn.execute(
                    """
                    INSERT INTO quote_cache (
                        instrument_id, provider, quality, source_timestamp, received_at, cached_at_epoch, payload_json
                    ) VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(instrument_id) DO UPDATE SET
                        provider = excluded.provider,
                        quality = excluded.quality,
                        source_timestamp = excluded.source_timestamp,
                        received_at = excluded.received_at,
                        cached_at_epoch = excluded.cached_at_epoch,
                        payload_json = excluded.payload_json
                    """,
                    (
                        snapshot.instrumentID,
                        snapshot.provider,
                        snapshot.quality.value,
                        _format_iso_utc(incoming_source),
                        _format_iso_utc(incoming_received),
                        now_epoch,
                        payload_json,
                    ),
                )
                self._conn.execute("COMMIT")
                return True
            except Exception:
                try:
                    self._conn.execute("ROLLBACK")
                except sqlite3.Error:
                    pass
                raise

    def append_intraday_points(
        self,
        *,
        instrument_id: str,
        trade_date: str,
        currency: str,
        previous_regular_close: float | None,
        points: list[tuple[dt.datetime, float]],
        provider: str,
        quality: QuoteQuality,
        delay_seconds: int | None,
    ) -> None:
        if not points:
            return
        with self._lock:
            self._conn.execute("BEGIN IMMEDIATE")
            try:
                for ts, price in points:
                    ts_utc = ts.astimezone(dt.timezone.utc) if ts.tzinfo else ts.replace(tzinfo=dt.timezone.utc)
                    ts_iso = _format_iso_utc(ts_utc)
                    self._conn.execute(
                        """
                        INSERT INTO intraday_history (
                            instrument_id, trade_date, timestamp_iso, timestamp_epoch,
                            price, currency, previous_regular_close, provider, quality, delay_seconds
                        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(instrument_id, timestamp_iso) DO UPDATE SET
                            price = excluded.price,
                            previous_regular_close = COALESCE(excluded.previous_regular_close, intraday_history.previous_regular_close),
                            provider = excluded.provider,
                            quality = excluded.quality,
                            delay_seconds = excluded.delay_seconds
                        """,
                        (
                            instrument_id,
                            trade_date,
                            ts_iso,
                            ts_utc.timestamp(),
                            float(price),
                            currency,
                            previous_regular_close,
                            provider,
                            quality.value,
                            delay_seconds,
                        ),
                    )
                # Keep table bounded per instrument (max 1000 recent samples).
                self._conn.execute(
                    """
                    DELETE FROM intraday_history
                    WHERE instrument_id = ?
                      AND timestamp_iso NOT IN (
                          SELECT timestamp_iso FROM intraday_history
                          WHERE instrument_id = ?
                          ORDER BY timestamp_epoch DESC
                          LIMIT 1000
                      )
                    """,
                    (instrument_id, instrument_id),
                )
                self._conn.execute("COMMIT")
            except Exception:
                try:
                    self._conn.execute("ROLLBACK")
                except sqlite3.Error:
                    pass
                raise

    def get_intraday_history(
        self,
        instrument_id: str,
        *,
        since_epoch: float | None = None,
        limit: int = 500,
    ) -> HistorySeries | None:
        with self._lock:
            if since_epoch is not None:
                rows = self._conn.execute(
                    """
                    SELECT timestamp_iso, price, currency, previous_regular_close, provider, quality, delay_seconds
                    FROM intraday_history
                    WHERE instrument_id = ? AND timestamp_epoch >= ?
                    ORDER BY timestamp_epoch ASC
                    LIMIT ?
                    """,
                    (instrument_id, since_epoch, limit),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    """
                    SELECT timestamp_iso, price, currency, previous_regular_close, provider, quality, delay_seconds
                    FROM intraday_history
                    WHERE instrument_id = ?
                    ORDER BY timestamp_epoch ASC
                    LIMIT ?
                    """,
                    (instrument_id, limit),
                ).fetchall()

            if not rows:
                return None

            last = rows[-1]
            points = [
                IntradayPoint(timestamp=_parse_iso_utc(str(r["timestamp_iso"])), price=float(r["price"]))
                for r in rows
            ]
            try:
                quality = QuoteQuality(str(last["quality"]))
            except ValueError:
                quality = QuoteQuality.UNAVAILABLE

            return HistorySeries(
                instrumentID=instrument_id,
                currency=str(last["currency"]),
                previousRegularClose=float(last["previous_regular_close"])
                if last["previous_regular_close"] is not None
                else None,
                points=points,
                provider=str(last["provider"]),
                quality=quality,
                delaySeconds=int(last["delay_seconds"]) if last["delay_seconds"] is not None else None,
                sampledAt=points[-1].timestamp,
                range="1d",
            )
