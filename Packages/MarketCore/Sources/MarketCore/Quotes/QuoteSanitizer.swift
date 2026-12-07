import Foundation

/// Unvalidated raw quote fields decoded from an external provider or bridge payload.
public struct RawQuotePayload: Sendable, Equatable {
    public let instrumentID: InstrumentID
    public let displayName: String?
    public let price: Double?
    public let currency: String?
    public let previousRegularClose: Double?
    public let change: Double?
    public let changePercent: Double?
    public let extendedPrice: Double?
    public let extendedChange: Double?
    public let extendedChangePercent: Double?
    public let extendedBasisLabel: String?
    public let session: SessionType
    public let sourceTimestamp: Date?
    public let receivedAt: Date
    public let provider: String
    public let quality: QuoteQuality
    public let delaySeconds: Int?
    public let dayHigh: Double?
    public let dayLow: Double?
    public let volume: Double?

    public init(
        instrumentID: InstrumentID,
        displayName: String? = nil,
        price: Double?,
        currency: String?,
        previousRegularClose: Double? = nil,
        change: Double? = nil,
        changePercent: Double? = nil,
        extendedPrice: Double? = nil,
        extendedChange: Double? = nil,
        extendedChangePercent: Double? = nil,
        extendedBasisLabel: String? = nil,
        session: SessionType = .unknown,
        sourceTimestamp: Date?,
        receivedAt: Date,
        provider: String,
        quality: QuoteQuality,
        delaySeconds: Int? = nil,
        dayHigh: Double? = nil,
        dayLow: Double? = nil,
        volume: Double? = nil
    ) {
        self.instrumentID = instrumentID
        self.displayName = displayName
        self.price = price
        self.currency = currency
        self.previousRegularClose = previousRegularClose
        self.change = change
        self.changePercent = changePercent
        self.extendedPrice = extendedPrice
        self.extendedChange = extendedChange
        self.extendedChangePercent = extendedChangePercent
        self.extendedBasisLabel = extendedBasisLabel
        self.session = session
        self.sourceTimestamp = sourceTimestamp
        self.receivedAt = receivedAt
        self.provider = provider
        self.quality = quality
        self.delaySeconds = delaySeconds
        self.dayHigh = dayHigh
        self.dayLow = dayLow
        self.volume = volume
    }
}

/// Reason a quote payload was rejected by `QuoteSanitizer`.
public enum QuoteRejectionReason: String, Sendable, Equatable {
    case nonFiniteOrNonPositivePrice
    case missingOrInvalidTimestamp
    case instrumentMismatch
    case currencyMismatch
    case staleOutOfOrderResponse
}

/// Outcome of validating and normalizing a quote snapshot.
public enum QuoteSanitizationResult: Sendable, Equatable {
    case accepted(QuoteSnapshot)
    case rejected(QuoteRejectionReason)

    public var snapshot: QuoteSnapshot? {
        if case .accepted(let snap) = self { return snap }
        return nil
    }
}

/// Guards quote data integrity: rejects NaN/<=0 prices, missing timestamps, wrong currencies,
/// misrouted symbols, and out-of-order responses older than cached timestamps.
public enum QuoteSanitizer {
    /// Maximum allowed clock skew between source timestamp and local receipt time (5 minutes).
    public static let maxAllowedFutureSkewSeconds: TimeInterval = 300

    public static func sanitize(
        _ raw: RawQuotePayload,
        expectedInstrument: InstrumentMetadata? = nil,
        existingCached: QuoteSnapshot? = nil
    ) -> QuoteSanitizationResult {
        guard let rawPrice = raw.price, rawPrice.isFinite, rawPrice > 0 else {
            return .rejected(.nonFiniteOrNonPositivePrice)
        }

        guard let sourceTimestamp = raw.sourceTimestamp,
              sourceTimestamp.timeIntervalSince1970.isFinite,
              sourceTimestamp > Date(timeIntervalSince1970: 0),
              sourceTimestamp <= raw.receivedAt.addingTimeInterval(maxAllowedFutureSkewSeconds) else {
            return .rejected(.missingOrInvalidTimestamp)
        }

        if let expectedInstrument, raw.instrumentID != expectedInstrument.id {
            return .rejected(.instrumentMismatch)
        }

        // Prevent older responses from overwriting newer quotes already stored in cache.
        if let existingCached {
            if sourceTimestamp < existingCached.sourceTimestamp || raw.receivedAt < existingCached.sourceTimestamp {
                return .rejected(.staleOutOfOrderResponse)
            }
        }

        let resolvedCurrency: String
        let trimmedCurrency = raw.currency?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isIndex = expectedInstrument?.isIndex ?? (raw.instrumentID.type == .index)

        if let expectedInstrument {
            let expectedUpper = expectedInstrument.currency.uppercased()
            let incomingUpper = trimmedCurrency.uppercased()
            if isIndex {
                if incomingUpper == "POINTS" || incomingUpper == "PTS" || incomingUpper.isEmpty {
                    resolvedCurrency = "points"
                } else if incomingUpper == expectedUpper {
                    resolvedCurrency = trimmedCurrency
                } else {
                    return .rejected(.currencyMismatch)
                }
            } else {
                guard !incomingUpper.isEmpty, incomingUpper == expectedUpper else {
                    return .rejected(.currencyMismatch)
                }
                resolvedCurrency = expectedInstrument.currency
            }
        } else {
            if trimmedCurrency.isEmpty {
                if isIndex {
                    resolvedCurrency = "points"
                } else {
                    return .rejected(.currencyMismatch)
                }
            } else {
                resolvedCurrency = trimmedCurrency
            }
        }

        // Previous close & change sanitization: never fabricate percentage change if prevClose <= 0 or missing.
        let cleanPrevClose: Double?
        let cleanChange: Double?
        let cleanChangePercent: Double?

        if let prev = raw.previousRegularClose, prev.isFinite, prev > 0 {
            cleanPrevClose = prev
            if let explicitChange = raw.change, explicitChange.isFinite {
                cleanChange = explicitChange
            } else {
                cleanChange = rawPrice - prev
            }
            if let explicitPct = raw.changePercent, explicitPct.isFinite {
                cleanChangePercent = explicitPct
            } else {
                cleanChangePercent = ((rawPrice - prev) / prev) * 100.0
            }
        } else {
            cleanPrevClose = nil
            cleanChange = nil
            cleanChangePercent = nil
        }

        // Extended-hours sanitization.
        let cleanExtPrice: Double?
        let cleanExtChange: Double?
        let cleanExtPercent: Double?
        let cleanExtBasis: String?

        if let ext = raw.extendedPrice, ext.isFinite, ext > 0 {
            cleanExtPrice = ext
            let basisFallbackPrice = rawPrice
            if let ec = raw.extendedChange, ec.isFinite {
                cleanExtChange = ec
            } else {
                cleanExtChange = ext - basisFallbackPrice
            }
            if let ep = raw.extendedChangePercent, ep.isFinite {
                cleanExtPercent = ep
            } else if basisFallbackPrice > 0 {
                cleanExtPercent = ((ext - basisFallbackPrice) / basisFallbackPrice) * 100.0
            } else {
                cleanExtPercent = nil
            }
            cleanExtBasis = raw.extendedBasisLabel ?? "相对常规收盘"
        } else {
            cleanExtPrice = nil
            cleanExtChange = nil
            cleanExtPercent = nil
            cleanExtBasis = nil
        }

        let cleanDayHigh = (raw.dayHigh?.isFinite == true && (raw.dayHigh ?? 0) > 0) ? raw.dayHigh : nil
        let cleanDayLow = (raw.dayLow?.isFinite == true && (raw.dayLow ?? 0) > 0) ? raw.dayLow : nil
        let cleanVolume = (raw.volume?.isFinite == true && (raw.volume ?? -1) >= 0) ? raw.volume : nil
        let cleanDelay = raw.delaySeconds.flatMap { $0 >= 0 ? $0 : nil }

        let resolvedName = raw.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName: String
        if let resolvedName, !resolvedName.isEmpty {
            displayName = resolvedName
        } else {
            displayName = expectedInstrument?.displayNameZh ?? raw.instrumentID.symbol
        }

        let snapshot = QuoteSnapshot(
            instrumentID: raw.instrumentID,
            displayName: displayName,
            price: rawPrice,
            currency: resolvedCurrency,
            previousRegularClose: cleanPrevClose,
            change: cleanChange,
            changePercent: cleanChangePercent,
            extendedPrice: cleanExtPrice,
            extendedChange: cleanExtChange,
            extendedChangePercent: cleanExtPercent,
            extendedBasisLabel: cleanExtBasis,
            session: raw.session,
            sourceTimestamp: sourceTimestamp,
            receivedAt: raw.receivedAt,
            provider: raw.provider,
            quality: raw.quality,
            delaySeconds: cleanDelay,
            dayHigh: cleanDayHigh,
            dayLow: cleanDayLow,
            volume: cleanVolume
        )

        return .accepted(snapshot)
    }

    public static func sanitize(
        _ snapshot: QuoteSnapshot,
        expectedInstrument: InstrumentMetadata? = nil,
        existingCached: QuoteSnapshot? = nil
    ) -> QuoteSanitizationResult {
        let raw = RawQuotePayload(
            instrumentID: snapshot.instrumentID,
            displayName: snapshot.displayName,
            price: snapshot.price,
            currency: snapshot.currency,
            previousRegularClose: snapshot.previousRegularClose,
            change: snapshot.change,
            changePercent: snapshot.changePercent,
            extendedPrice: snapshot.extendedPrice,
            extendedChange: snapshot.extendedChange,
            extendedChangePercent: snapshot.extendedChangePercent,
            extendedBasisLabel: snapshot.extendedBasisLabel,
            session: snapshot.session,
            sourceTimestamp: snapshot.sourceTimestamp,
            receivedAt: snapshot.receivedAt,
            provider: snapshot.provider,
            quality: snapshot.quality,
            delaySeconds: snapshot.delaySeconds,
            dayHigh: snapshot.dayHigh,
            dayLow: snapshot.dayLow,
            volume: snapshot.volume
        )
        return sanitize(raw, expectedInstrument: expectedInstrument, existingCached: existingCached)
    }

    public static func sanitizeOrNil(
        _ raw: RawQuotePayload,
        expectedInstrument: InstrumentMetadata? = nil,
        existingCached: QuoteSnapshot? = nil
    ) -> QuoteSnapshot? {
        sanitize(raw, expectedInstrument: expectedInstrument, existingCached: existingCached).snapshot
    }

    /// Evaluates quote freshness relative to exchange schedule.
    /// Natural market closure preserves the last valid snapshot as `.eod` rather than flagging an error.
    public static func markStaleIfNeeded(
        _ snapshot: QuoteSnapshot,
        marketStatus: MarketStatus,
        now: Date,
        maxAgeSeconds: TimeInterval = 300
    ) -> QuoteSnapshot {
        if snapshot.quality == .demoPreview || snapshot.quality == .unavailable {
            return snapshot
        }

        if marketStatus.isClosed {
            if snapshot.quality == .realtime || snapshot.quality == .delayed {
                return snapshot.withQuality(.eod)
            }
            return snapshot
        }

        guard marketStatus.isTradingActive else {
            return snapshot
        }

        let effectiveWindow = maxAgeSeconds + Double(max(0, snapshot.delaySeconds ?? 0))
        if now.timeIntervalSince(snapshot.sourceTimestamp) > effectiveWindow {
            return snapshot.withQuality(.stale)
        }
        return snapshot
    }

    /// Filters non-finite or non-positive points and orders sparkline points chronologically.
    public static func sanitizeIntraday(_ series: IntradaySeries) -> IntradaySeries? {
        let validPoints = series.points
            .filter { $0.price.isFinite && $0.price > 0 && $0.timestamp.timeIntervalSince1970.isFinite }
            .sorted { $0.timestamp < $1.timestamp }

        var deduped: [IntradayPoint] = []
        deduped.reserveCapacity(validPoints.count)
        for point in validPoints {
            if let last = deduped.last, last.timestamp == point.timestamp {
                deduped[deduped.count - 1] = point
            } else {
                deduped.append(point)
            }
        }

        guard !deduped.isEmpty else { return nil }
        let cleanPrev = (series.previousRegularClose?.isFinite == true && (series.previousRegularClose ?? 0) > 0)
            ? series.previousRegularClose
            : nil

        return IntradaySeries(
            instrumentID: series.instrumentID,
            currency: series.currency,
            previousRegularClose: cleanPrev,
            points: deduped,
            provider: series.provider,
            quality: series.quality,
            delaySeconds: series.delaySeconds,
            sampledAt: series.sampledAt
        )
    }
}
