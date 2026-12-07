"""Pytest fixtures providing sandbox-safe temporary directories inside Server/tests."""

from __future__ import annotations

import shutil
import uuid
from pathlib import Path
from typing import Iterator

import pytest

_TEST_TMP_ROOT = Path(__file__).resolve().parent / ".tmp"


@pytest.fixture
def tmp_path() -> Iterator[Path]:
    """Provide an isolated temporary directory without touching restricted OS user temp paths."""
    _TEST_TMP_ROOT.mkdir(parents=True, exist_ok=True)
    run_dir = _TEST_TMP_ROOT / f"case-{uuid.uuid4().hex[:12]}"
    run_dir.mkdir(parents=True, exist_ok=True)
    try:
        yield run_dir
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)
        try:
            if _TEST_TMP_ROOT.exists() and not any(_TEST_TMP_ROOT.iterdir()):
                _TEST_TMP_ROOT.rmdir()
        except OSError:
            pass
