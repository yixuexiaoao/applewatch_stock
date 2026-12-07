"""Constant-time dual-scope Bearer token authentication."""

from __future__ import annotations

import hashlib
import secrets
from dataclasses import dataclass
from typing import Literal

from fastapi import Request

from .config import Settings
from .models import AppError

AuthScope = Literal["read", "write"]
AuthRole = Literal["read", "write", "dev_unauthenticated"]


@dataclass(frozen=True, slots=True)
class AuthContext:
    role: AuthRole
    client_key: str


def _token_fingerprint(token: str) -> str:
    """One-way truncated digest for rate-limit bucketing without retaining raw token."""
    return "tok:" + hashlib.sha256(token.encode("utf-8")).hexdigest()[:16]


def _extract_bearer_token(authorization_header: str | None) -> str | None:
    if not authorization_header:
        return None
    parts = authorization_header.strip().split(None, 1)
    if len(parts) != 2:
        return None
    scheme, token = parts[0], parts[1].strip()
    if scheme.lower() != "bearer" or not token:
        return None
    return token


def authenticate_request(
    request: Request,
    settings: Settings,
    required_scope: AuthScope = "read",
) -> AuthContext:
    """Authenticate an incoming request using constant-time token comparison.

    - MW_WRITE_TOKEN grants both write and read access.
    - MW_READ_TOKEN grants read access only; write endpoints return 403.
    - Missing/invalid tokens return 401.
    - Unauthenticated access is allowed ONLY when no tokens are configured AND
      MW_ALLOW_UNAUTHENTICATED_DEV=true.
    """
    if not settings.has_any_token:
        if settings.allow_unauthenticated_dev:
            client_host = request.client.host if request.client else "unknown"
            return AuthContext(role="dev_unauthenticated", client_key=f"dev:{client_host}")
        raise AppError(
            status_code=401,
            code="UNAUTHORIZED",
            message="Authentication is required; server tokens are not configured",
        )

    token = _extract_bearer_token(request.headers.get("Authorization"))
    if token is None:
        raise AppError(
            status_code=401,
            code="UNAUTHORIZED",
            message="Missing or malformed Bearer token",
            headers={"WWW-Authenticate": "Bearer"},
        )

    token_bytes = token.encode("utf-8")
    is_write = bool(settings.write_token) and secrets.compare_digest(
        token_bytes, settings.write_token.encode("utf-8")
    )
    is_read = bool(settings.read_token) and secrets.compare_digest(
        token_bytes, settings.read_token.encode("utf-8")
    )

    if not is_write and not is_read:
        raise AppError(
            status_code=401,
            code="UNAUTHORIZED",
            message="Invalid authentication token",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if required_scope == "write" and not is_write:
        raise AppError(
            status_code=403,
            code="FORBIDDEN",
            message="Write token required for configuration updates",
        )

    role: AuthRole = "write" if is_write else "read"
    return AuthContext(role=role, client_key=_token_fingerprint(token))
