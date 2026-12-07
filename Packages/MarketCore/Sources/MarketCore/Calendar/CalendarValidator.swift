import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Validation errors produced when parsing or verifying a `MarketCalendarFile`.
public enum CalendarValidationError: Error, Sendable, Equatable {
    case decodingFailed(String)
    case unsupportedSchemaVersion(Int)
    case invalidTimezone(String)
    case invalidDateFormat(String)
    case invalidCoverageRange(start: String, end: String)
    case invalidWeekdays([Int])
    case emptyDefaultSessions
    case invalidSessionTime(String)
    case overlappingOrUnorderedSessions(context: String)
    case sessionSpanExceeds24Hours(context: String)
    case invalidRandomCloseWindow(context: String)
    case unsortedOrDuplicateOverrides(String)
    case invalidOverrideSessions(date: String)
    case invalidDefaultIndex(String)
    case invalidSHA256Format(String)
    case sha256Mismatch(expected: String, actual: String)
}

/// Validates market calendar schema, timezone, session intervals, overrides, and SHA-256 integrity.
public enum CalendarValidator {
    /// Decodes, structurally validates, and optionally checks the embedded SHA-256 digest of a calendar JSON payload.
    public static func validate(
        data: Data,
        expectedRawSHA256: String? = nil,
        verifyEmbeddedSHA256: Bool = true
    ) throws -> MarketCalendarFile {
        if let expectedRawSHA256 {
            let expectedNormalized = expectedRawSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard isValidHexSHA256(expectedNormalized) else {
                throw CalendarValidationError.invalidSHA256Format(expectedRawSHA256)
            }
            let actualRaw = sha256Hex(of: data)
            if actualRaw != expectedNormalized {
                // Allow callers that pass the canonical payload digest (without sha256 key) instead of raw file hash.
                let canonical = (try? computeCanonicalPayloadSHA256(from: data)) ?? ""
                if canonical != expectedNormalized {
                    throw CalendarValidationError.sha256Mismatch(expected: expectedNormalized, actual: actualRaw)
                }
            }
        }

        let calendar: MarketCalendarFile
        do {
            calendar = try JSONDecoder().decode(MarketCalendarFile.self, from: data)
        } catch {
            throw CalendarValidationError.decodingFailed(String(describing: error))
        }

        try validate(calendar)

        if verifyEmbeddedSHA256 {
            let declared = calendar.sha256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let computed = try computeCanonicalPayloadSHA256(from: data)
            if computed != declared {
                throw CalendarValidationError.sha256Mismatch(expected: declared, actual: computed)
            }
        }

        return calendar
    }

    /// Validates all structural and scheduling invariants of a decoded `MarketCalendarFile`.
    public static func validate(_ calendar: MarketCalendarFile) throws {
        guard calendar.schemaVersion == 1 else {
            throw CalendarValidationError.unsupportedSchemaVersion(calendar.schemaVersion)
        }
        guard TimeZone(identifier: calendar.timezone) != nil else {
            throw CalendarValidationError.invalidTimezone(calendar.timezone)
        }
        guard parseLocalDate(calendar.coverageStart) != nil else {
            throw CalendarValidationError.invalidDateFormat(calendar.coverageStart)
        }
        guard parseLocalDate(calendar.coverageEnd) != nil else {
            throw CalendarValidationError.invalidDateFormat(calendar.coverageEnd)
        }
        guard parseLocalDate(calendar.verifiedUntil) != nil else {
            throw CalendarValidationError.invalidDateFormat(calendar.verifiedUntil)
        }
        guard calendar.coverageStart <= calendar.coverageEnd else {
            throw CalendarValidationError.invalidCoverageRange(
                start: calendar.coverageStart,
                end: calendar.coverageEnd
            )
        }

        let weekdaySet = Set(calendar.defaultWeekdays)
        guard !calendar.defaultWeekdays.isEmpty,
              weekdaySet.count == calendar.defaultWeekdays.count,
              calendar.defaultWeekdays.allSatisfy({ (1...7).contains($0) }) else {
            throw CalendarValidationError.invalidWeekdays(calendar.defaultWeekdays)
        }

        guard !calendar.defaultSessions.isEmpty else {
            throw CalendarValidationError.emptyDefaultSessions
        }
        try validateSessions(calendar.defaultSessions, context: "defaultSessions")

        var previousDate: String?
        for item in calendar.dailyOverrides {
            guard parseLocalDate(item.date) != nil else {
                throw CalendarValidationError.invalidDateFormat(item.date)
            }
            if let prev = previousDate, item.date <= prev {
                throw CalendarValidationError.unsortedOrDuplicateOverrides(item.date)
            }
            previousDate = item.date

            if item.kind == .unknown {
                throw CalendarValidationError.invalidOverrideSessions(date: item.date)
            }
            if item.kind.isClosedDay {
                if !item.sessions.isEmpty {
                    throw CalendarValidationError.invalidOverrideSessions(date: item.date)
                }
            } else {
                if item.sessions.isEmpty {
                    throw CalendarValidationError.invalidOverrideSessions(date: item.date)
                }
                try validateSessions(item.sessions, context: "override:\(item.date)")
            }
        }

        for indexRaw in calendar.defaultIndices {
            guard InstrumentID(rawValue: indexRaw) != nil else {
                throw CalendarValidationError.invalidDefaultIndex(indexRaw)
            }
        }

        guard isValidHexSHA256(calendar.sha256) else {
            throw CalendarValidationError.invalidSHA256Format(calendar.sha256)
        }
    }

    /// Computes canonical SHA-256 matching Python `json.dumps(payload_without_sha, sort_keys=True, ensure_ascii=False, separators=(",", ":"))`.
    public static func computeCanonicalPayloadSHA256(from jsonData: Data) throws -> String {
        let root: CanonicalJSONValue
        do {
            root = try JSONDecoder().decode(CanonicalJSONValue.self, from: jsonData)
        } catch {
            throw CalendarValidationError.decodingFailed(String(describing: error))
        }

        guard case .object(var dict) = root else {
            throw CalendarValidationError.decodingFailed("Top-level calendar JSON must be an object")
        }
        dict.removeValue(forKey: "sha256")
        let canonicalString = CanonicalJSONValue.object(dict).serializedCanonical()
        return sha256Hex(of: Data(canonicalString.utf8))
    }

    /// Computes SHA-256 hex digest of a `MarketCalendarFile` ignoring its `sha256` property.
    public static func computeCanonicalPayloadSHA256(for calendar: MarketCalendarFile) throws -> String {
        let data = try JSONEncoder().encode(calendar)
        return try computeCanonicalPayloadSHA256(from: data)
    }

    /// Parses `YYYY-MM-DD` strictly.
    public static func parseLocalDate(_ string: String) -> (year: Int, month: Int, day: Int)? {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              (1970...2100).contains(year),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return nil
        }

        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = gregorian.date(from: comps) else { return nil }
        let check = gregorian.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return (year, month, day)
    }

    /// Parses `HH:mm` strictly (`00:00` through `24:00`).
    public static func parseLocalTime(_ string: String) -> (hour: Int, minute: Int)? {
        let parts = string.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].count == 2, parts[1].count == 2,
              let hour = Int(parts[0]),
              let minute = Int(parts[1]) else {
            return nil
        }
        if hour == 24 && minute == 0 {
            return (24, 0)
        }
        guard (0...23).contains(hour), (0...59).contains(minute) else {
            return nil
        }
        return (hour, minute)
    }

    public static func sha256Hex(of data: Data) -> String {
        #if canImport(CryptoKit)
        let digest = CryptoKit.SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return FallbackSHA256.hashHex(data)
        #endif
    }

    private static func isValidHexSHA256(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 64 else { return false }
        return trimmed.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9")
                || (scalar >= "a" && scalar <= "f")
                || (scalar >= "A" && scalar <= "F")
        }
    }

    private static func validateSessions(_ sessions: [SessionTemplate], context: String) throws {
        var lastEndMinute = -1
        var firstStartMinute: Int?

        for session in sessions {
            guard session.type != .unknown else {
                throw CalendarValidationError.invalidSessionTime("\(context): unknown session type")
            }
            guard let start = parseLocalTime(session.startLocal),
                  let end = parseLocalTime(session.endLocal) else {
                throw CalendarValidationError.invalidSessionTime("\(context): \(session.startLocal)-\(session.endLocal)")
            }

            let startMin = start.hour * 60 + start.minute
            var endMin = end.hour * 60 + end.minute
            if session.crossesMidnight == true || endMin <= startMin {
                endMin += 24 * 60
            }

            guard endMin > startMin else {
                throw CalendarValidationError.invalidSessionTime("\(context): zero-length interval")
            }
            guard endMin - startMin <= 24 * 60 else {
                throw CalendarValidationError.sessionSpanExceeds24Hours(context: context)
            }
            if firstStartMinute == nil {
                firstStartMinute = startMin
            }
            guard startMin >= lastEndMinute else {
                throw CalendarValidationError.overlappingOrUnorderedSessions(context: context)
            }
            lastEndMinute = endMin

            if session.randomCloseEarliestLocal != nil || session.randomCloseLatestLocal != nil {
                guard let earliestStr = session.randomCloseEarliestLocal,
                      let latestStr = session.randomCloseLatestLocal,
                      let earliest = parseLocalTime(earliestStr),
                      let latest = parseLocalTime(latestStr) else {
                    throw CalendarValidationError.invalidRandomCloseWindow(context: context)
                }
                var earliestMin = earliest.hour * 60 + earliest.minute
                var latestMin = latest.hour * 60 + latest.minute
                if earliestMin < startMin { earliestMin += 24 * 60 }
                if latestMin < startMin { latestMin += 24 * 60 }
                guard earliestMin >= startMin,
                      earliestMin <= latestMin,
                      latestMin <= endMin else {
                    throw CalendarValidationError.invalidRandomCloseWindow(context: context)
                }
            }
        }

        if let first = firstStartMinute, lastEndMinute - first > 24 * 60 {
            throw CalendarValidationError.sessionSpanExceeds24Hours(context: context)
        }
    }
}

/// Canonical JSON AST that preserves Boolean vs Integer types and matches Python's `ensure_ascii=False` encoding.
private enum CanonicalJSONValue: Decodable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([CanonicalJSONValue])
    case object([String: CanonicalJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolVal = try? container.decode(Bool.self) {
            self = .bool(boolVal)
        } else if let intVal = try? container.decode(Int64.self) {
            self = .int(intVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .double(doubleVal)
        } else if let stringVal = try? container.decode(String.self) {
            self = .string(stringVal)
        } else if let arrayVal = try? container.decode([CanonicalJSONValue].self) {
            self = .array(arrayVal)
        } else if let objectVal = try? container.decode([String: CanonicalJSONValue].self) {
            self = .object(objectVal)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func serializedCanonical() -> String {
        switch self {
        case .null:
            return "null"
        case .bool(let value):
            return value ? "true" : "false"
        case .int(let value):
            return String(value)
        case .double(let value):
            return String(value)
        case .string(let value):
            return Self.escapeJSONString(value)
        case .array(let elements):
            return "[" + elements.map { $0.serializedCanonical() }.joined(separator: ",") + "]"
        case .object(let dict):
            let sortedKeys = dict.keys.sorted { lhs, rhs in
                lhs.unicodeScalars.lexicographicallyPrecedes(rhs.unicodeScalars) { $0.value < $1.value }
            }
            let pairs = sortedKeys.compactMap { key -> String? in
                guard let val = dict[key] else { return nil }
                return "\(Self.escapeJSONString(key)):\(val.serializedCanonical())"
            }
            return "{" + pairs.joined(separator: ",") + "}"
        }
    }

    private static func escapeJSONString(_ value: String) -> String {
        var result = "\""
        result.reserveCapacity(value.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: result.append("\\\"")
            case 0x5C: result.append("\\\\")
            case 0x08: result.append("\\b")
            case 0x0C: result.append("\\f")
            case 0x0A: result.append("\\n")
            case 0x0D: result.append("\\r")
            case 0x09: result.append("\\t")
            case 0x00..<0x20:
                result.append(String(format: "\\u%04x", scalar.value))
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        result.append("\"")
        return result
    }
}

#if !canImport(CryptoKit)
private enum FallbackSHA256 {
    static func hashHex(_ data: Data) -> String {
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
        ]
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
        ]

        var bytes = [UInt8](data)
        let bitLength = UInt64(bytes.count) * 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 {
            bytes.append(0x00)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            bytes.append(UInt8((bitLength >> UInt64(shift)) & 0xff))
        }

        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

        for chunkStart in stride(from: 0, to: bytes.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let idx = chunkStart + i * 4
                w[i] = (UInt32(bytes[idx]) << 24)
                    | (UInt32(bytes[idx + 1]) << 16)
                    | (UInt32(bytes[idx + 2]) << 8)
                    | UInt32(bytes[idx + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }

            var a = h[0], b = h[1], c = h[2], d = h[3]
            var e = h[4], f = h[5], g = h[6], hh = h[7]

            for i in 0..<64 {
                let S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ ((~e) & g)
                let temp1 = hh &+ S1 &+ ch &+ k[i] &+ w[i]
                let S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = S0 &+ maj

                hh = g; g = f; f = e; e = d &+ temp1
                d = c; c = b; b = a; a = temp1 &+ temp2
            }

            h[0] = h[0] &+ a; h[1] = h[1] &+ b; h[2] = h[2] &+ c; h[3] = h[3] &+ d
            h[4] = h[4] &+ e; h[5] = h[5] &+ f; h[6] = h[6] &+ g; h[7] = h[7] &+ hh
        }

        return h.map { String(format: "%08x", $0) }.joined()
    }
}
#endif
