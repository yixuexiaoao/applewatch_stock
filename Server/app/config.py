"""Environment configuration and secret-safe logging setup for MarketWrist server."""

from __future__ import annotations

import logging
import os
import re
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

ProviderModeName = Literal["clock_only", "demo_preview", "twelvedata", "finnhub"]

_VALID_PROVIDER_MODES: dict[str, ProviderModeName] = {
    "clock_only": "clock_only",
    "clockonly": "clock_only",
    "demo_preview": "demo_preview",
    "demopreview": "demo_preview",
    "twelvedata": "twelvedata",
    "twelve_data": "twelvedata",
    "finnhub": "finnhub",
}


def _parse_bool(raw: str | None, default: bool = False) -> bool:
    if raw is None:
        return default
    normalized = raw.strip().lower()
    if normalized in {"1", "true", "yes", "on"}:
        return True
    if normalized in {"0", "false", "no", "off", ""}:
        return False
    return default


def _parse_int(raw: str | None, default: int, minimum: int, maximum: int) -> int:
    if raw is None or not raw.strip():
        return default
    try:
        value = int(raw.strip())
    except ValueError:
        return default
    return max(minimum, min(maximum, value))


def _parse_float(raw: str | None, default: float, minimum: float, maximum: float) -> float:
    if raw is None or not raw.strip():
        return default
    try:
        value = float(raw.strip())
    except ValueError:
        return default
    return max(minimum, min(maximum, value))


def resolve_default_calendars_dir() -> Path:
    """Locate calendar JSON directory from container mount or repository Resources/Calendars."""
    server_dir = Path(__file__).resolve().parent.parent
    repo_calendars = server_dir.parent / "Resources" / "Calendars"
    container_calendars = Path("/app/calendars")
    local_calendars = server_dir / "calendars"

    for candidate in (container_calendars, repo_calendars, local_calendars):
        if candidate.is_dir() and any(candidate.glob("*.json")):
            return candidate
    return repo_calendars


def _normalize_provider_mode(raw: str | None) -> ProviderModeName:
    if not raw:
        return "clock_only"
    key = raw.strip().lower().replace("-", "_")
    return _VALID_PROVIDER_MODES.get(key, "clock_only")


@dataclass(frozen=True, slots=True)
class Settings:
    """Immutable runtime settings loaded from environment variables."""

    read_token: str | None
    write_token: str | None
    allow_unauthenticated_dev: bool
    data_dir: Path
    calendars_dir: Path
    provider_mode: ProviderModeName
    twelvedata_api_key: str | None
    finnhub_api_key: str | None
    rate_limit_per_min: int
    max_batch_size: int
    log_level: str
    quote_cache_ttl_seconds: int = 30
    http_timeout_seconds: float = 7.0
    app_version: str = "1.0.0"

    def __repr__(self) -> str:
        # Never expose tokens or API keys in repr / exception tracebacks / logs.
        return (
            "Settings("
            f"read_token={'[SET]' if self.read_token else '[UNSET]'}, "
            f"write_token={'[SET]' if self.write_token else '[UNSET]'}, "
            f"allow_unauthenticated_dev={self.allow_unauthenticated_dev}, "
            f"provider_mode={self.provider_mode!r}, "
            f"rate_limit_per_min={self.rate_limit_per_min}, "
            f"max_batch_size={self.max_batch_size}, "
            f"log_level={self.log_level!r}"
            ")"
        )

    @property
    def has_any_token(self) -> bool:
        return bool(self.read_token or self.write_token)

    @property
    def db_path(self) -> Path:
        return self.data_dir / "marketwrist.db"

    @classmethod
    def from_env(cls) -> "Settings":
        server_dir = Path(__file__).resolve().parent.parent

        raw_read = (os.getenv("MW_READ_TOKEN") or "").strip() or None
        raw_write = (os.getenv("MW_WRITE_TOKEN") or "").strip() or None
        allow_dev = _parse_bool(os.getenv("MW_ALLOW_UNAUTHENTICATED_DEV"), default=False)

        raw_data_dir = (os.getenv("MW_DATA_DIR") or "").strip()
        if raw_data_dir:
            data_dir = Path(raw_data_dir)
            if not data_dir.is_absolute():
                data_dir = (server_dir / data_dir).resolve()
        else:
            data_dir = (server_dir / "data").resolve()

        raw_calendars_dir = (os.getenv("MW_CALENDARS_DIR") or "").strip()
        if raw_calendars_dir:
            calendars_dir = Path(raw_calendars_dir)
            if not calendars_dir.is_absolute():
                calendars_dir = (server_dir / calendars_dir).resolve()
        else:
            calendars_dir = resolve_default_calendars_dir()

        provider_mode = _normalize_provider_mode(os.getenv("MW_PROVIDER_MODE"))
        td_key = (os.getenv("MW_TWELVEDATA_API_KEY") or "").strip() or None
        fh_key = (os.getenv("MW_FINNHUB_API_KEY") or "").strip() or None

        rate_limit = _parse_int(os.getenv("MW_RATE_LIMIT_PER_MIN"), default=120, minimum=1, maximum=10_000)
        max_batch = _parse_int(os.getenv("MW_MAX_BATCH_SIZE"), default=30, minimum=1, maximum=30)
        cache_ttl = _parse_int(os.getenv("MW_QUOTE_CACHE_TTL_SECONDS"), default=30, minimum=1, maximum=3600)
        http_timeout = _parse_float(os.getenv("MW_HTTP_TIMEOUT_SECONDS"), default=7.0, minimum=1.0, maximum=10.0)

        raw_level = (os.getenv("MW_LOG_LEVEL") or "INFO").strip().upper()
        log_level = raw_level if raw_level in {"DEBUG", "INFO", "WARNING", "ERROR", "CRITICAL"} else "INFO"

        return cls(
            read_token=raw_read,
            write_token=raw_write,
            allow_unauthenticated_dev=allow_dev,
            data_dir=data_dir,
            calendars_dir=calendars_dir,
            provider_mode=provider_mode,
            twelvedata_api_key=td_key,
            finnhub_api_key=fh_key,
            rate_limit_per_min=rate_limit,
            max_batch_size=max_batch,
            log_level=log_level,
            quote_cache_ttl_seconds=cache_ttl,
            http_timeout_seconds=http_timeout,
        )


class SecretRedactingFilter(logging.Filter):
    """Logging filter that redacts configured secrets and bearer/apikey patterns."""

    _BEARER_RE = re.compile(r"(?i)(Bearer\s+)[A-Za-z0-9._\-~+/=]+")
    _QUERY_SECRET_RE = re.compile(r"(?i)((?:apikey|api_key|token|secret)=)[^&\s]+")

    def __init__(self, secrets_to_mask: list[str] | None = None) -> None:
        super().__init__()
        self._secrets = [s for s in (secrets_to_mask or []) if s and len(s) >= 4]

    def sanitize(self, text: str) -> str:
        result = self._BEARER_RE.sub(r"\1[REDACTED]", text)
        result = self._QUERY_SECRET_RE.sub(r"\1[REDACTED]", result)
        for secret in self._secrets:
            if secret in result:
                result = result.replace(secret, "[REDACTED]")
        return result

    def filter(self, record: logging.LogRecord) -> bool:
        try:
            rendered = record.getMessage()
            sanitized = self.sanitize(rendered)
            if sanitized != rendered:
                record.msg = sanitized
                record.args = ()
        except Exception:
            pass
        return True


def configure_logging(settings: Settings) -> logging.Logger:
    """Configure application logger with secret redaction."""
    logger = logging.getLogger("marketwrist")
    level = getattr(logging, settings.log_level, logging.INFO)
    logger.setLevel(level)

    if not logger.handlers:
        handler = logging.StreamHandler()
        handler.setFormatter(
            logging.Formatter("%(asctime)s %(levelname)s [%(name)s] %(message)s")
        )
        logger.addHandler(handler)

    secrets_list = [
        s
        for s in (
            settings.read_token,
            settings.write_token,
            settings.twelvedata_api_key,
            settings.finnhub_api_key,
        )
        if s
    ]
    redact_filter = SecretRedactingFilter(secrets_list)
    for handler in logger.handlers:
        handler.filters = [f for f in handler.filters if not isinstance(f, SecretRedactingFilter)]
        handler.addFilter(redact_filter)
        handler.setLevel(level)

    # Also protect uvicorn / httpx loggers against leaking URL apikeys.
    for ext_name in ("uvicorn.access", "httpx", "httpcore"):
        ext_logger = logging.getLogger(ext_name)
        for handler in ext_logger.handlers:
            handler.filters = [f for f in handler.filters if not isinstance(f, SecretRedactingFilter)]
            handler.addFilter(redact_filter)

    return logger
