#!/usr/bin/env python3
"""Comprehensive static verification for MarketWrist Swift sources, XcodeGen config,
assets, entitlements, secret hygiene, and cross-module public API consistency.

Works with Python 3.10+ standard library (uses PyYAML if available, with a
built-in fallback parser for project.yml). Exits non-zero on any failure.
"""

from __future__ import annotations

import argparse
import json
import plistlib
import re
import struct
import sys
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent

SWIFT_SCAN_ROOTS = ("Packages", "Apps", "Widgets")
FORBIDDEN_MARKETCORE_IMPORTS = {"UIKit", "SwiftUI", "WatchKit", "WidgetKit", "AppKit", "Cocoa"}
FORBIDDEN_MARKETUI_IMPORTS = {"UIKit", "WatchKit", "WidgetKit", "AppKit", "Cocoa"}

# Expected shared public symbols from MarketCore and MarketUI consumed by Apps/Widgets.
EXPECTED_MARKETCORE_TYPES = {
    "MarketID",
    "MarketDescriptor",
    "MarketStatus",
    "SessionType",
    "OverrideKind",
    "MarketCalendarFile",
    "SessionTemplate",
    "DailyOverride",
    "RandomCloseWindow",
    "ResolvedSession",
    "MarketEvaluation",
    "InstrumentType",
    "InstrumentID",
    "InstrumentMetadata",
    "QuoteQuality",
    "QuoteSnapshot",
    "IntradayPoint",
    "IntradaySeries",
    "DefaultCatalog",
    "ColorConvention",
    "TimezoneDisplayMode",
    "ProviderMode",
    "WatchlistGroup",
    "ReminderRule",
    "UserConfig",
    "ConfigMerger",
    "CalendarValidator",
    "CalendarRepository",
    "CalendarSource",
    "ClockProtocol",
    "SystemClock",
    "FixedClock",
    "SessionEngine",
    "PhaseGuidance",
    "ChangeDisplayFormat",
    "ComplicationStyle",
    "QuoteSanitizer",
    "QuoteCacheStore",
    "QuoteProvider",
    "QuoteProviderFactory",
    "ClockOnlyQuoteProvider",
    "DemoPreviewQuoteProvider",
    "MarketWristServerQuoteProvider",
    "TwelveDataQuoteProvider",
    "FinnhubQuoteProvider",
    "AdaptivePollingController",
    "NetworkPathObserver",
    "SharedContainerResolver",
    "SecretStore",
    "KeychainStore",
    "InMemorySecretStore",
    "KeychainKey",
    "DeepLinkRoute",
    "DiagnosticLogger",
    "LogSanitizer",
    "MarketReminderScheduler",
    "ReminderAuthorizationState",
}

EXPECTED_MARKETUI_TYPES = {
    "MarketTheme",
    "MarketFormatters",
    "SessionStatusBadge",
    "PriceChangeView",
    "SafeCountdownText",
    "SessionTimelineBar",
    "IntradaySparklineView",
}

# Files where regex/test fixtures intentionally depict sample secrets/emails/UDIDs.
SECRET_SCAN_ALLOWLIST_FILES = {
    "Packages/MarketCore/Sources/MarketCore/Runtime/DiagnosticLogger.swift",
    "Packages/MarketCore/Tests/MarketCoreTests/ConfigAndRuntimeTests.swift",
    "Packages/MarketCore/Tests/MarketCoreTests/QuoteAndSanitizerTests.swift",
    "Server/app/config.py",
    "Server/tests/test_server.py",
    "Scripts/mac_auto_resign.sh",
    "Scripts/verify_swift_static.py",
}

PLACEHOLDER_EMAIL_DOMAINS = ("example.com", "example.org", "example.net", "invalid", "localhost")
PLACEHOLDER_TOKEN_MARKERS = (
    "replace-with-",
    "your_",
    "your-",
    "example",
    "dummy",
    "test",
    "mock",
    "sample",
    "placeholder",
    "[redacted",
    "demo",
)

IGNORED_SCAN_DIRS = {
    ".git",
    ".venv",
    "__pycache__",
    ".pytest_cache",
    ".build",
    "build",
    "DerivedData",
    ".swiftpm",
}

SCAN_EXTENSIONS = {
    ".swift",
    ".py",
    ".sh",
    ".yml",
    ".yaml",
    ".xcconfig",
    ".template",
    ".plist",
    ".entitlements",
    ".md",
    ".json",
    ".example",
}


class SwiftLexResult:
    def __init__(self, code_only: str, errors: list[str]) -> None:
        self.code_only = code_only
        self.errors = errors


def lex_and_check_swift(source: str, rel_path: str) -> SwiftLexResult:
    """Lex a Swift source file to validate comments, strings (raw & multiline),
    string interpolations \\(...), and balanced (), [], {}.

    Returns stripped code (comments replaced with spaces, string literals
    replaced with safe placeholders) alongside any lexical/balance errors.
    """
    n = len(source)
    i = 0
    line = 1
    out: list[str] = []
    errors: list[str] = []
    # Stack entries: (expected_close_char, open_line, mode)
    # mode is "code" or "interp:<hash_count>:<multiline_bool>"
    bracket_stack: list[tuple[str, int, str]] = []
    pairs = {"{": "}", "(": ")", "[": "]"}
    closing_to_opening = {"}": "{", ")": "(", "]": "["}

    # Stack of active string literal frames paused while inside string interpolation:
    # each frame is (hash_count, is_multiline, start_line, paren_depth_at_entry)
    string_stack: list[tuple[int, bool, int, int]] = []

    def count_hashes(idx: int) -> int:
        c = 0
        while idx + c < n and source[idx + c] == "#":
            c += 1
        return c

    def skip_block_comment(start_idx: int, start_line: int) -> tuple[int, int]:
        nonlocal out
        depth = 1
        idx = start_idx + 2
        cur_line = start_line
        out.append("  ")
        while idx < n and depth > 0:
            ch = source[idx]
            if ch == "/" and idx + 1 < n and source[idx + 1] == "*":
                depth += 1
                out.append("  ")
                idx += 2
                continue
            if ch == "*" and idx + 1 < n and source[idx + 1] == "/":
                depth -= 1
                out.append("  ")
                idx += 2
                continue
            if ch == "\n":
                cur_line += 1
                out.append("\n")
            else:
                out.append(" ")
            idx += 1
        if depth > 0:
            errors.append(f"{rel_path}:{start_line}: Unterminated /* ... */ block comment")
        return idx, cur_line

    def consume_string(idx: int, start_line: int, hashes: int, is_multiline: bool) -> tuple[int, int, bool]:
        """Consume string body until closing delimiter or interpolation start.
        Returns (next_idx, new_line, entered_interpolation).
        """
        nonlocal out
        cur_line = start_line
        out.append('"')
        while idx < n:
            ch = source[idx]
            if ch == "\n":
                if not is_multiline:
                    errors.append(f"{rel_path}:{start_line}: Unterminated single-line string literal")
                    return idx, cur_line, False
                cur_line += 1
                out.append("\n")
                idx += 1
                continue

            # Check closing delimiter
            if is_multiline:
                if source.startswith('"""', idx):
                    after = idx + 3
                    if hashes == 0 or source[after : after + hashes] == "#" * hashes:
                        out.append('"')
                        return after + hashes, cur_line, False
            else:
                if ch == '"':
                    after = idx + 1
                    if hashes == 0 or source[after : after + hashes] == "#" * hashes:
                        out.append('"')
                        return after + hashes, cur_line, False

            # Check escape / interpolation: \ followed by `hashes` '#' chars
            if ch == "\\":
                if source[idx + 1 : idx + 1 + hashes] == "#" * hashes:
                    after_hashes = idx + 1 + hashes
                    if after_hashes < n and source[after_hashes] == "(":
                        # Enter string interpolation!
                        string_stack.append((hashes, is_multiline, start_line, len(bracket_stack)))
                        bracket_stack.append((")", cur_line, "interp"))
                        out.append("(")
                        return after_hashes + 1, cur_line, True
                    # Normal escape sequence (skip escaped character)
                    if after_hashes < n:
                        if source[after_hashes] == "\n":
                            cur_line += 1
                            out.append("\n")
                        idx = after_hashes + 1
                        continue
            idx += 1

        errors.append(f"{rel_path}:{start_line}: Unterminated string literal")
        return idx, cur_line, False

    while i < n:
        ch = source[i]

        if ch == "\n":
            line += 1
            out.append("\n")
            i += 1
            continue

        # Single-line comment //
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            while i < n and source[i] != "\n":
                out.append(" ")
                i += 1
            continue

        # Nested block comment /* ... */
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            i, line = skip_block_comment(i, line)
            continue

        # Check raw string start: #+"..."#+ or #+"""..."""#+
        if ch == "#":
            h = count_hashes(i)
            after_h = i + h
            if after_h < n and source[after_h] == '"':
                if source.startswith('"""', after_h):
                    i, line, _ = consume_string(after_h + 3, line, h, True)
                else:
                    i, line, _ = consume_string(after_h + 1, line, h, False)
                continue
            out.append(ch)
            i += 1
            continue

        # Standard / multiline string "..." or """..."""
        if ch == '"':
            if source.startswith('"""', i):
                i, line, _ = consume_string(i + 3, line, 0, True)
            else:
                i, line, _ = consume_string(i + 1, line, 0, False)
            continue

        # Brackets
        if ch in pairs:
            bracket_stack.append((pairs[ch], line, "code"))
            out.append(ch)
            i += 1
            continue

        if ch in closing_to_opening:
            if not bracket_stack:
                errors.append(f"{rel_path}:{line}: Unexpected closing '{ch}' with empty stack")
                out.append(ch)
                i += 1
                continue
            expected_close, open_line, mode = bracket_stack.pop()
            if expected_close != ch:
                errors.append(
                    f"{rel_path}:{line}: Mismatched closing '{ch}', expected '{expected_close}' opened at line {open_line}"
                )
                out.append(ch)
                i += 1
                continue
            out.append(ch)
            i += 1
            if mode == "interp" and string_stack:
                hashes, is_multiline, s_line, _ = string_stack.pop()
                i, line, _ = consume_string(i, line, hashes, is_multiline)
            continue

        out.append(ch)
        i += 1

    for expected_close, open_line, mode in bracket_stack:
        kind = "string interpolation '(" if mode == "interp" else f"'{closing_to_opening[expected_close]}'"
        errors.append(f"{rel_path}:{open_line}: Unclosed {kind} (missing '{expected_close}')")

    return SwiftLexResult("".join(out), errors)


def _fallback_parse_project_yml(text: str) -> dict[str, Any]:
    """Minimal fallback parser for project.yml when PyYAML is not installed."""
    # Extract key paths and settings directly if PyYAML isn't installed.
    try:
        import yaml  # type: ignore

        loaded = yaml.safe_load(text)
        if isinstance(loaded, dict):
            return loaded
    except ImportError:
        pass

    # Pure-stdlib indentation-aware subset parser sufficient for our project.yml structure.
    lines = [
        line.split("#", 1)[0].rstrip()
        for line in text.splitlines()
        if line.strip() and not line.lstrip().startswith("#")
    ]

    def parse_scalar(val: str) -> Any:
        v = val.strip()
        if v in ("true", "True"):
            return True
        if v in ("false", "False"):
            return False
        if (v.startswith('"') and v.endswith('"')) or (v.startswith("'") and v.endswith("'")):
            return v[1:-1]
        if v.startswith("[") and v.endswith("]"):
            inner = v[1:-1].strip()
            if not inner:
                return []
            return [parse_scalar(part) for part in inner.split(",")]
        return v

    def parse_block(idx: int, indent: int) -> tuple[Any, int]:
        is_list = lines[idx].lstrip().startswith("- ")
        if is_list:
            arr: list[Any] = []
            while idx < len(lines):
                cur = lines[idx]
                cur_indent = len(cur) - len(cur.lstrip(" "))
                if cur_indent < indent or not cur.lstrip().startswith("- "):
                    break
                if cur_indent > indent:
                    break
                rest = cur.lstrip()[2:].strip()
                if ":" in rest and not rest.startswith('"'):
                    k, v = rest.split(":", 1)
                    item: dict[str, Any] = {}
                    v = v.strip()
                    if v:
                        item[k.strip()] = parse_scalar(v)
                    idx += 1
                    if idx < len(lines):
                        nxt_indent = len(lines[idx]) - len(lines[idx].lstrip(" "))
                        if nxt_indent > indent:
                            sub, idx = parse_block(idx, nxt_indent)
                            if isinstance(sub, dict):
                                item.update(sub)
                    arr.append(item)
                else:
                    arr.append(parse_scalar(rest))
                    idx += 1
            return arr, idx

        obj: dict[str, Any] = {}
        while idx < len(lines):
            cur = lines[idx]
            cur_indent = len(cur) - len(cur.lstrip(" "))
            if cur_indent < indent:
                break
            if cur_indent > indent:
                idx += 1
                continue
            stripped = cur.lstrip()
            if stripped.startswith("- "):
                break
            k, v = stripped.split(":", 1)
            k = k.strip()
            v = v.strip()
            idx += 1
            if v:
                obj[k] = parse_scalar(v)
            else:
                if idx < len(lines):
                    nxt_indent = len(lines[idx]) - len(lines[idx].lstrip(" "))
                    if nxt_indent > cur_indent:
                        sub, idx = parse_block(idx, nxt_indent)
                        obj[k] = sub
                    else:
                        obj[k] = {}
                else:
                    obj[k] = {}
        return obj, idx

    parsed, _ = parse_block(0, 0)
    if not isinstance(parsed, dict):
        raise ValueError("project.yml root must be a mapping")
    return parsed


def check_swift_files(repo_root: Path) -> tuple[list[str], dict[str, Any]]:
    errors: list[str] = []
    stats: dict[str, Any] = {
        "swift_files": 0,
        "marketcore_files": 0,
        "marketui_files": 0,
        "widget_views": 0,
    }

    swift_files: list[Path] = []
    for root_name in SWIFT_SCAN_ROOTS:
        root_dir = repo_root / root_name
        if root_dir.is_dir():
            swift_files.extend(sorted(root_dir.rglob("*.swift")))

    stats["swift_files"] = len(swift_files)
    if len(swift_files) == 0:
        errors.append("No .swift files found under Packages/, Apps/, or Widgets/")
        return errors, stats

    import_re = re.compile(r"^\s*import\s+([A-Za-z_][A-Za-z0-9_]*)", re.MULTILINE)
    timer_style_re = re.compile(r"Text\s*\([^;{}]*?\bstyle\s*:\s*\.timer\b", re.DOTALL)
    direct_timer_re = re.compile(r"\bstyle\s*:\s*\.timer\b")

    for path in swift_files:
        rel = path.relative_to(repo_root).as_posix()
        text = path.read_text(encoding="utf-8")

        lex = lex_and_check_swift(text, rel)
        errors.extend(lex.errors)

        # Check forbidden Text(..., style: .timer) in code outside comments/strings
        if timer_style_re.search(lex.code_only) or direct_timer_re.search(lex.code_only):
            errors.append(f"{rel}: Forbidden SwiftUI `.timer` text style detected (use SafeCountdownText instead)")

        # Check import boundaries for MarketCore and MarketUI
        imports = set(import_re.findall(lex.code_only))
        if rel.startswith("Packages/MarketCore/"):
            stats["marketcore_files"] += 1
            bad = sorted(imports & FORBIDDEN_MARKETCORE_IMPORTS)
            if bad:
                errors.append(f"{rel}: Forbidden framework import(s) in MarketCore: {bad}")
        elif rel.startswith("Packages/MarketUI/"):
            stats["marketui_files"] += 1
            bad = sorted(imports & FORBIDDEN_MARKETUI_IMPORTS)
            if bad:
                errors.append(f"{rel}: Forbidden framework import(s) in MarketUI: {bad}")

        # Check WidgetKit views use .containerBackground(
        if rel.startswith("Widgets/Watch/Views/"):
            stats["widget_views"] += 1
            if ".containerBackground(" not in lex.code_only:
                errors.append(f"{rel}: Widget view missing required `.containerBackground(` modifier")

    if stats["widget_views"] < 3:
        errors.append(f"Expected >= 3 widget view files under Widgets/Watch/Views/, found {stats['widget_views']}")

    errors.extend(_check_watch_widget_v1_1_rules(repo_root))

    return errors, stats


def _extract_brace_block(code: str, open_brace_idx: int) -> str:
    """Extracts a balanced `{ ... }` block starting at `open_brace_idx`."""
    depth = 0
    for idx in range(open_brace_idx, len(code)):
        ch = code[idx]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return code[open_brace_idx : idx + 1]
    return code[open_brace_idx:]


def _check_watch_widget_v1_1_rules(repo_root: Path) -> list[str]:
    """Validates v1.1.0 WidgetKit bundle, MarketClockQuickWidget, and placeholder safety rules."""
    errors: list[str] = []
    widgets_dir = repo_root / "Widgets" / "Watch"
    if not widgets_dir.is_dir():
        return ["Missing Widgets/Watch directory"]

    widget_files = sorted(widgets_dir.rglob("*.swift"))
    code_by_rel: dict[str, str] = {}
    for wf in widget_files:
        rel = wf.relative_to(repo_root).as_posix()
        lex = lex_and_check_swift(wf.read_text(encoding="utf-8"), rel)
        code_by_rel[rel] = lex.code_only

    combined_widget_code = "\n".join(code_by_rel.values())
    if "Bundle.module" in combined_widget_code:
        errors.append("Widgets/Watch must never access `Bundle.module` directly (.appex crash risk)")
    for forbidden_intent_token in ("import AppIntents", "AppIntentConfiguration", "WidgetConfigurationIntent"):
        if forbidden_intent_token in combined_widget_code:
            errors.append(
                f"Widgets/Watch must remain pure StaticConfiguration without `{forbidden_intent_token}` "
                "(avoids WatchBridge Bundle ID rewrite mismatch with Metadata.appintents)"
            )

    bundle_code = code_by_rel.get("Widgets/Watch/MarketWristWidgetsBundle.swift", "")
    if not bundle_code:
        errors.append("Missing Widgets/Watch/MarketWristWidgetsBundle.swift")
    else:
        for required_token in (
            "MarketClockQuickWidget",
            "StaticConfiguration",
            "MarketClockQuickProvider",
        ):
            if required_token not in combined_widget_code:
                errors.append(f"Widgets/Watch missing required v1.1.0 symbol `{required_token}`")
        if "MarketClockQuickWidget()" not in bundle_code:
            errors.append("Widgets/Watch/MarketWristWidgetsBundle.swift must register `MarketClockQuickWidget()`")

    provider_files = {rel: code for rel, code in code_by_rel.items() if rel.startswith("Widgets/Watch/Providers/")}
    combined_provider_code = "\n".join(provider_files.values())
    if "CalendarRepository.sharedLightweight" not in combined_provider_code:
        errors.append("Widgets/Watch/Providers must reuse `CalendarRepository.sharedLightweight`")

    placeholder_re = re.compile(r"\bfunc\s+placeholder\s*\([^)]*\)\s*->[^{]*\{")
    for rel, code in provider_files.items():
        for match in placeholder_re.finditer(code):
            block = _extract_brace_block(code, match.end() - 1)
            for forbidden in ("CalendarRepository", "QuoteCacheStore", "WidgetDataLoader"):
                if forbidden in block:
                    errors.append(
                        f"{rel}: `placeholder(in:)` must be pure in-memory and must not reference `{forbidden}`"
                    )

    return errors


def check_public_api_cross_reference(repo_root: Path) -> tuple[list[str], dict[str, int]]:
    errors: list[str] = []

    def collect_public_symbols(sources_dir: Path) -> set[str]:
        symbols: set[str] = set()
        decl_re = re.compile(
            r"\b(?:public|open)\s+(?:final\s+)?(?:actor|class|struct|enum|protocol|typealias)\s+([A-Za-z_][A-Za-z0-9_]*)"
        )
        for swift_file in sources_dir.rglob("*.swift"):
            text = swift_file.read_text(encoding="utf-8")
            lex = lex_and_check_swift(text, swift_file.relative_to(repo_root).as_posix())
            symbols.update(decl_re.findall(lex.code_only))
        return symbols

    core_dir = repo_root / "Packages" / "MarketCore" / "Sources" / "MarketCore"
    ui_dir = repo_root / "Packages" / "MarketUI" / "Sources" / "MarketUI"

    core_public = collect_public_symbols(core_dir)
    ui_public = collect_public_symbols(ui_dir)

    missing_core = sorted(EXPECTED_MARKETCORE_TYPES - core_public)
    missing_ui = sorted(EXPECTED_MARKETUI_TYPES - ui_public)
    if missing_core:
        errors.append(f"Packages/MarketCore missing expected public type(s): {missing_core}")
    if missing_ui:
        errors.append(f"Packages/MarketUI missing expected public type(s): {missing_ui}")

    # Verify explicitly qualified `MarketCore.Symbol` and `MarketUI.Symbol` references in Apps/ and Widgets/
    qualified_core_re = re.compile(r"\bMarketCore\.([A-Z][A-Za-z0-9_]*)")
    qualified_ui_re = re.compile(r"\bMarketUI\.([A-Z][A-Za-z0-9_]*)")
    all_declared_package_types = core_public | ui_public

    referenced_core_types: set[str] = set()
    referenced_ui_types: set[str] = set()

    for root_name in ("Apps", "Widgets"):
        for swift_file in (repo_root / root_name).rglob("*.swift"):
            rel = swift_file.relative_to(repo_root).as_posix()
            lex = lex_and_check_swift(swift_file.read_text(encoding="utf-8"), rel)
            code = lex.code_only

            for sym in qualified_core_re.findall(code):
                if sym not in core_public:
                    errors.append(f"{rel}: Qualified reference MarketCore.{sym} not found in MarketCore public types")
            for sym in qualified_ui_re.findall(code):
                if sym not in ui_public:
                    errors.append(f"{rel}: Qualified reference MarketUI.{sym} not found in MarketUI public types")

            for sym in EXPECTED_MARKETCORE_TYPES:
                if re.search(rf"\b{re.escape(sym)}\b", code):
                    referenced_core_types.add(sym)
            for sym in EXPECTED_MARKETUI_TYPES:
                if re.search(rf"\b{re.escape(sym)}\b", code):
                    referenced_ui_types.add(sym)

    for sym in sorted(referenced_core_types | referenced_ui_types):
        if sym not in all_declared_package_types:
            errors.append(f"Apps/Widgets reference '{sym}' which is not declared public in Packages/")

    # Check specific static helper signatures frequently invoked across Apps/Widgets
    expected_methods = [
        (core_dir, "ConfigMerger", "merge("),
        (core_dir, "CalendarRepository", "refreshCalendar("),
        (core_dir, "CalendarRepository", "sharedLightweight"),
        (core_dir, "SessionEngine", "relaySorted("),
        (core_dir, "SessionEngine", "includeOvernight"),
        (core_dir, "MarketEvaluation", "phaseGuidance"),
        (core_dir, "MarketEvaluation", "ringProgress"),
        (core_dir, "QuoteProviderFactory", "makeProvider("),
        (core_dir, "DeepLinkRoute", "parse("),
        (core_dir, "DiagnosticLogger", "exportSanitizedText("),
        (core_dir, "MarketReminderScheduler", "syncReminders("),
        (ui_dir, "MarketTheme", "trendColor("),
        (ui_dir, "MarketFormatters", "countdownString("),
        (ui_dir, "MarketFormatters", "compactCountdownString("),
        (ui_dir, "MarketFormatters", "ultraCompactCountdownString("),
        (ui_dir, "MarketFormatters", "exchangeLocalClockString("),
        (ui_dir, "MarketFormatters", "changeDisplayString("),
        (ui_dir, "SafeCountdownText", "init("),
    ]
    package_texts: dict[Path, str] = {}
    for pkg_dir in (core_dir, ui_dir):
        package_texts[pkg_dir] = "\n".join(
            p.read_text(encoding="utf-8") for p in pkg_dir.rglob("*.swift")
        )
    for pkg_dir, type_name, method_sig in expected_methods:
        if method_sig not in package_texts[pkg_dir]:
            errors.append(f"Expected public API member {type_name}.{method_sig} missing in {pkg_dir.name}")

    return errors, {
        "core_public_types": len(core_public),
        "ui_public_types": len(ui_public),
        "apps_widgets_verified_refs": len(referenced_core_types) + len(referenced_ui_types),
    }


def check_secrets_and_pii(repo_root: Path) -> list[str]:
    errors: list[str] = []

    high_confidence_secret_res = [
        ("OpenAI-style key", re.compile(r"\bsk-(?:proj-|live-)?[A-Za-z0-9]{20,}\b")),
        ("GitHub PAT", re.compile(r"\b(?:ghp|gho|ghu|ghs|github_pat)_[A-Za-z0-9_]{20,}\b")),
        ("AWS Access Key", re.compile(r"\bAKIA[0-9A-Z]{16}\b")),
        ("Slack Token", re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")),
        ("Apple UDID", re.compile(r"\b00008\d{3}-[0-9A-Fa-f]{12,16}\b")),
    ]
    env_secret_re = re.compile(
        r"^\s*(?:MW_READ_TOKEN|MW_WRITE_TOKEN|MW_TWELVEDATA_API_KEY|MW_FINNHUB_API_KEY|MW_DEVELOPMENT_TEAM)\s*=\s*([^\s#\"']+)"
    )
    email_re = re.compile(r"\b[A-Za-z0-9._%+-]+@([A-Za-z0-9.-]+\.[A-Za-z]{2,})\b")

    for path in sorted(repo_root.rglob("*")):
        if not path.is_file():
            continue
        if any(part in IGNORED_SCAN_DIRS or part.endswith(".xcodeproj") for part in path.parts):
            continue
        if path.suffix.lower() not in SCAN_EXTENSIONS and not path.name.endswith(".env.example"):
            continue
        rel = path.relative_to(repo_root).as_posix()
        if rel in SECRET_SCAN_ALLOWLIST_FILES or rel == "Config/LocalSigning.xcconfig":
            continue

        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue

        for label, pattern in high_confidence_secret_res:
            for m in pattern.finditer(text):
                errors.append(f"{rel}: Possible plaintext {label} detected ({m.group(0)[:12]}...)")

        for line_no, line in enumerate(text.splitlines(), 1):
            env_m = env_secret_re.match(line)
            if env_m:
                val = env_m.group(1).strip()
                lower_val = val.lower()
                if val and val != "YOUR_TEAM_ID" and not any(tok in lower_val for tok in PLACEHOLDER_TOKEN_MARKERS):
                    errors.append(f"{rel}:{line_no}: Non-placeholder credential value in committed config")

            for em in email_re.finditer(line):
                domain = em.group(1).lower()
                if domain not in PLACEHOLDER_EMAIL_DOMAINS:
                    errors.append(f"{rel}:{line_no}: Non-placeholder email address detected (@{domain})")

    return errors


def _read_png_header(png_path: Path) -> tuple[int, int, int, int] | None:
    data = png_path.read_bytes()
    if len(data) < 33 or data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
        return None
    width, height, bit_depth, color_type = struct.unpack(">IIBB", data[16:26])
    return width, height, bit_depth, color_type


def check_project_and_bundle_alignment(repo_root: Path) -> list[str]:
    errors: list[str] = []

    version_path = repo_root / "VERSION"
    xcconfig_path = repo_root / "Config" / "Base.xcconfig"
    template_path = repo_root / "Config" / "LocalSigning.xcconfig.template"
    project_yml_path = repo_root / "project.yml"

    for req_file in (version_path, xcconfig_path, template_path, project_yml_path):
        if not req_file.is_file():
            errors.append(f"Missing required build config file: {req_file.relative_to(repo_root).as_posix()}")

    if errors:
        return errors

    version_str = version_path.read_text(encoding="utf-8").strip()
    if version_str != "1.3.0":
        errors.append(f"VERSION must be '1.3.0', got {version_str!r}")

    xcconfig_text = xcconfig_path.read_text(encoding="utf-8")
    for expected_line in (
        "MW_BUNDLE_ID_PREFIX = com.marketwrist",
        f"MW_MARKETING_VERSION = {version_str}",
        "MW_BUILD_NUMBER = 5",
        '#include? "LocalSigning.xcconfig"',
    ):
        if expected_line not in xcconfig_text:
            errors.append(f"Config/Base.xcconfig missing required setting: {expected_line}")

    project = _fallback_parse_project_yml(project_yml_path.read_text(encoding="utf-8"))
    if project.get("name") != "MarketWrist":
        errors.append(f"project.yml name must be 'MarketWrist', got {project.get('name')!r}")

    config_files = project.get("configFiles") or {}
    for cfg_name in ("Debug", "Release"):
        cfg_rel = config_files.get(cfg_name)
        if cfg_rel != "Config/Base.xcconfig":
            errors.append(f"project.yml configFiles.{cfg_name} should be 'Config/Base.xcconfig', got {cfg_rel!r}")

    packages = project.get("packages") or {}
    for pkg_name in ("MarketCore", "MarketUI"):
        pkg_spec = packages.get(pkg_name) or {}
        pkg_path = repo_root / str(pkg_spec.get("path", ""))
        if not (pkg_path / "Package.swift").is_file():
            errors.append(f"project.yml package {pkg_name} missing Package.swift at {pkg_path}")

    targets = project.get("targets") or {}
    expected_targets = {
        "MarketWrist": {
            "type": "application",
            "platform": "iOS",
            "bundle_id": "$(MW_BUNDLE_ID_PREFIX).app",
            "info_plist": "Apps/iOS/Info.plist",
            "entitlements": "Apps/iOS/MarketWrist.entitlements",
            "icon_dir": "Apps/iOS/Resources/Assets.xcassets/AppIcon.appiconset",
        },
        "MarketWristWatch": {
            "type": "application",
            "platform": "watchOS",
            "bundle_id": "$(MW_BUNDLE_ID_PREFIX).app.watchkitapp",
            "info_plist": "Apps/Watch/Info.plist",
            "entitlements": "Apps/Watch/MarketWristWatch.entitlements",
            "icon_dir": "Apps/Watch/Resources/Assets.xcassets/AppIcon.appiconset",
        },
        "MarketWristWatchWidgets": {
            "type": "app-extension",
            "platform": "watchOS",
            "bundle_id": "$(MW_BUNDLE_ID_PREFIX).app.watchkitapp.widgets",
            "info_plist": "Widgets/Watch/Info.plist",
            "entitlements": "Widgets/Watch/MarketWristWatchWidgets.entitlements",
            "icon_dir": None,
        },
    }

    for target_name, spec in expected_targets.items():
        t_cfg = targets.get(target_name)
        if not isinstance(t_cfg, dict):
            errors.append(f"project.yml missing target '{target_name}'")
            continue

        if t_cfg.get("type") != spec["type"]:
            errors.append(f"Target {target_name} type must be {spec['type']!r}, got {t_cfg.get('type')!r}")
        if t_cfg.get("platform") != spec["platform"]:
            errors.append(f"Target {target_name} platform must be {spec['platform']!r}, got {t_cfg.get('platform')!r}")

        base_settings = ((t_cfg.get("settings") or {}).get("base")) or {}
        if base_settings.get("PRODUCT_BUNDLE_IDENTIFIER") != spec["bundle_id"]:
            errors.append(
                f"Target {target_name} PRODUCT_BUNDLE_IDENTIFIER must be {spec['bundle_id']!r}, "
                f"got {base_settings.get('PRODUCT_BUNDLE_IDENTIFIER')!r}"
            )
        if base_settings.get("INFOPLIST_FILE") != spec["info_plist"]:
            errors.append(f"Target {target_name} INFOPLIST_FILE mismatch: {base_settings.get('INFOPLIST_FILE')!r}")
        if base_settings.get("CODE_SIGN_ENTITLEMENTS") != spec["entitlements"]:
            errors.append(
                f"Target {target_name} CODE_SIGN_ENTITLEMENTS mismatch: {base_settings.get('CODE_SIGN_ENTITLEMENTS')!r}"
            )

        # Verify source paths exist
        sources = t_cfg.get("sources") or []
        for src in sources:
            src_rel = src["path"] if isinstance(src, dict) else str(src)
            src_abs = repo_root / src_rel
            if not src_abs.exists():
                errors.append(f"Target {target_name} source path does not exist: {src_rel}")

        if target_name in ("MarketWristWatch", "MarketWristWatchWidgets"):
            has_calendar_folder = any(
                isinstance(src, dict)
                and src.get("path") == "Resources/Calendars"
                and src.get("type") == "folder"
                and src.get("buildPhase") == "resources"
                for src in sources
            )
            if not has_calendar_folder:
                errors.append(
                    f"Target {target_name} sources must embed `Resources/Calendars` "
                    "(type: folder, buildPhase: resources)"
                )

        if target_name == "MarketWristWatchWidgets":
            ext_api_only = base_settings.get("APPLICATION_EXTENSION_API_ONLY")
            if ext_api_only is not True and str(ext_api_only).strip().upper() != "YES":
                errors.append(
                    "Target MarketWristWatchWidgets settings.base must set APPLICATION_EXTENSION_API_ONLY: YES"
                )
            deps = t_cfg.get("dependencies") or []
            has_app_intents_sdk = any(
                isinstance(dep, dict) and dep.get("sdk") == "AppIntents.framework"
                for dep in deps
            )
            if has_app_intents_sdk:
                errors.append(
                    "Target MarketWristWatchWidgets must not link `sdk: AppIntents.framework` "
                    "(pure StaticConfiguration for WatchBridge compatibility)"
                )

        # Verify plist and entitlements parse cleanly
        plist_abs = repo_root / spec["info_plist"]
        ent_abs = repo_root / spec["entitlements"]
        for p_file in (plist_abs, ent_abs):
            if not p_file.is_file():
                errors.append(f"Missing plist/entitlements file: {p_file.relative_to(repo_root).as_posix()}")
            else:
                try:
                    with p_file.open("rb") as fh:
                        plistlib.load(fh)
                except Exception as exc:
                    errors.append(f"Invalid plist XML in {p_file.relative_to(repo_root).as_posix()}: {exc}")

        if spec["icon_dir"]:
            icon_dir_abs = repo_root / str(spec["icon_dir"])
            contents_json = icon_dir_abs / "Contents.json"
            icon_png = icon_dir_abs / "icon-1024.png"
            if not contents_json.is_file() or not icon_png.is_file():
                errors.append(f"Missing AppIcon assets in {spec['icon_dir']}")
            else:
                try:
                    c_data = json.loads(contents_json.read_text(encoding="utf-8"))
                    if not c_data.get("images"):
                        errors.append(f"{spec['icon_dir']}/Contents.json has empty images")
                except Exception as exc:
                    errors.append(f"Invalid JSON in {spec['icon_dir']}/Contents.json: {exc}")
                header = _read_png_header(icon_png)
                if header != (1024, 1024, 8, 2):
                    errors.append(
                        f"{spec['icon_dir']}/icon-1024.png must be 1024x1024 8-bit RGB (no alpha), got {header}"
                    )

    # Verify iOS Info.plist URL schemes, launch screen, and local network usage description
    ios_plist_path = repo_root / "Apps" / "iOS" / "Info.plist"
    if ios_plist_path.is_file():
        with ios_plist_path.open("rb") as fh:
            ios_info = plistlib.load(fh)
        if "UILaunchScreen" not in ios_info:
            errors.append("Apps/iOS/Info.plist must include UILaunchScreen")
        if ios_info.get("LSRequiresIPhoneOS") is not True:
            errors.append("Apps/iOS/Info.plist must set LSRequiresIPhoneOS = true")
        if not str(ios_info.get("NSLocalNetworkUsageDescription", "")).strip():
            errors.append("Apps/iOS/Info.plist must include non-empty NSLocalNetworkUsageDescription")
        ios_schemes = [
            s
            for item in (ios_info.get("CFBundleURLTypes") or [])
            for s in (item.get("CFBundleURLSchemes") or [])
        ]
        if "marketwrist" not in ios_schemes:
            errors.append("Apps/iOS/Info.plist CFBundleURLTypes must register 'marketwrist' scheme")
        if ios_info.get("MWAppGroupID") != "$(MW_APP_GROUP_ID)":
            errors.append("Apps/iOS/Info.plist must include MWAppGroupID = '$(MW_APP_GROUP_ID)'")

    # Verify Watch Info.plist companion pairing & independent flag, and Widget extension point
    watch_plist_path = repo_root / "Apps" / "Watch" / "Info.plist"
    if watch_plist_path.is_file():
        with watch_plist_path.open("rb") as fh:
            watch_info = plistlib.load(fh)
        if watch_info.get("WKApplication") is not True:
            errors.append("Apps/Watch/Info.plist must set WKApplication = true")
        if watch_info.get("WKRunsIndependentlyOfCompanionApp") is not True:
            errors.append("Apps/Watch/Info.plist must set WKRunsIndependentlyOfCompanionApp = true")
        if watch_info.get("WKCompanionAppBundleIdentifier") != "$(MW_BUNDLE_ID_PREFIX).app":
            errors.append(
                "Apps/Watch/Info.plist WKCompanionAppBundleIdentifier must be '$(MW_BUNDLE_ID_PREFIX).app', "
                f"got {watch_info.get('WKCompanionAppBundleIdentifier')!r}"
            )
        if watch_info.get("MWAppGroupID") != "$(MW_APP_GROUP_ID)":
            errors.append("Apps/Watch/Info.plist must include MWAppGroupID = '$(MW_APP_GROUP_ID)'")
        watch_schemes = [
            s
            for item in (watch_info.get("CFBundleURLTypes") or [])
            for s in (item.get("CFBundleURLSchemes") or [])
        ]
        if "marketwrist" not in watch_schemes:
            errors.append("Apps/Watch/Info.plist CFBundleURLTypes must register 'marketwrist' scheme")

    widget_plist_path = repo_root / "Widgets" / "Watch" / "Info.plist"
    if widget_plist_path.is_file():
        with widget_plist_path.open("rb") as fh:
            widget_info = plistlib.load(fh)
        ext_id = (widget_info.get("NSExtension") or {}).get("NSExtensionPointIdentifier")
        if ext_id != "com.apple.widgetkit-extension":
            errors.append(f"Widgets/Watch/Info.plist NSExtensionPointIdentifier invalid: {ext_id!r}")
        widget_display_name = str(widget_info.get("CFBundleDisplayName", "")).strip()
        if not widget_display_name or "$(" in widget_display_name:
            errors.append(f"Widgets/Watch/Info.plist CFBundleDisplayName invalid: {widget_display_name!r}")
        if widget_info.get("MWAppGroupID") != "$(MW_APP_GROUP_ID)":
            errors.append("Widgets/Watch/Info.plist must include MWAppGroupID = '$(MW_APP_GROUP_ID)'")

    ci_yml_path = repo_root / ".github" / "workflows" / "ci.yml"
    if ci_yml_path.is_file():
        try:
            import yaml  # type: ignore

            ci_data = yaml.safe_load(ci_yml_path.read_text(encoding="utf-8"))
            if not isinstance(ci_data, dict) or "jobs" not in ci_data:
                errors.append(".github/workflows/ci.yml must parse as mapping with 'jobs'")
        except ImportError:
            pass
        except Exception as exc:
            errors.append(f".github/workflows/ci.yml YAML parse error: {exc}")

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Static verification for MarketWrist repository.")
    parser.add_argument("--repo-root", type=Path, default=REPO_ROOT)
    args = parser.parse_args(argv)
    root = args.repo_root.resolve()

    all_errors: list[str] = []

    swift_errors, swift_stats = check_swift_files(root)
    all_errors.extend(swift_errors)

    xref_errors, xref_stats = check_public_api_cross_reference(root)
    all_errors.extend(xref_errors)

    secret_errors = check_secrets_and_pii(root)
    all_errors.extend(secret_errors)

    proj_errors = check_project_and_bundle_alignment(root)
    all_errors.extend(proj_errors)

    if all_errors:
        print(f"Static verification FAILED with {len(all_errors)} error(s):", file=sys.stderr)
        for err in all_errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print(
        "Static verification PASSED:\n"
        f"  - Swift files balanced & clean   : {swift_stats['swift_files']} files "
        f"(MarketCore={swift_stats['marketcore_files']}, MarketUI={swift_stats['marketui_files']}, "
        f"WidgetViews={swift_stats['widget_views']})\n"
        f"  - Forbidden `.timer` / imports   : 0 violations\n"
        f"  - Cross-module public symbols    : MarketCore={xref_stats['core_public_types']} types, "
        f"MarketUI={xref_stats['ui_public_types']} types, verified refs={xref_stats['apps_widgets_verified_refs']}\n"
        "  - Secret / UDID / Email hygiene  : 0 leaks\n"
        "  - project.yml / plists / icons   : 100% aligned & verified"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
