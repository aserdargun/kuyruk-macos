import Foundation

public enum CodexAllowance: Equatable, Sendable { case available, blocked(Date?), unknown }

public enum Limits {
    private struct Window: Decodable { let usedPercent: Double; let resetsAt: Double? }
    private struct Bucket: Decodable {
        let limitId: String?
        let primary: Window?
        let secondary: Window?
        let rateLimitReachedType: String?
    }
    private struct Result: Decodable {
        let rateLimits: Bucket?
        let rateLimitsByLimitId: [String: Bucket]?
    }

    public static func codex(_ data: Data, now: Date) -> CodexAllowance {
        guard let result = try? JSONDecoder().decode(Result.self, from: data) else { return .unknown }
        let fallback = result.rateLimits.flatMap { ($0.limitId == nil || $0.limitId == "codex") ? $0 : nil }
        guard let bucket = result.rateLimitsByLimitId?["codex"] ?? fallback else { return .unknown }
        let windows = [bucket.primary, bucket.secondary].compactMap { $0 }
        let exhausted = windows.filter { $0.usedPercent >= 100 }
        if !exhausted.isEmpty {
            let future = exhausted.compactMap(\.resetsAt).map(Date.init(timeIntervalSince1970:)).filter { $0 > now }
            return .blocked(future.count == exhausted.count ? future.max() : nil)
        }
        if bucket.rateLimitReachedType != nil { return .blocked(nil) }
        return windows.isEmpty ? .unknown : .available
    }

    // Called only on a desktop alert/status region. Conversation text is never a quota signal.
    public static func desktopAlert(_ text: String, now: Date, calendar: Calendar = .current) -> Hold? {
        let value = text.folded
        let recovered = ["limits have reset", "limit has reset", "limits were reset", "limit has been reset",
                         "limitleri sifirlandi", "limitlerin sifirlandi", "limitleri yenilendi", "limitlerin yenilendi",
                         "approaching your", "approaching the", "almost reached", "running low"]
        guard !recovered.contains(where: value.contains) else { return nil }
        let hardSignals = ["out of messages", "too many requests", "limit reached", "reached your limit",
                           "hit your limit", "reached the limit", "limite ulasildi", "sinira ulasildi", "limitlere ulasildi"]
        let quotaWords = ["usage limit", "rate limit", "message limit", "limit for ", "kullanim limit", "kullanim sinir",
                          "mesaj limit", "mesaj sinir", "istek limit", "limitin dol", "limitini doldur", "limitini ast"]
        let exhausted = ["reach", "hit ", "exceed", "try again", "resets", "retry", "limitin dol", "doldur",
                         "ulas", "tekrar dene", "yeniden dene", "limitini ast"]
        guard hardSignals.contains(where: value.contains) || (quotaWords.contains(where: value.contains) && exhausted.contains(where: value.contains)) else { return nil }
        return Hold(until: resetDate(in: value, now: now, calendar: calendar), source: .desktop,
                    reason: String(text.prefix(380)))
    }

    public static func explicitlyUnsent(_ text: String) -> Bool {
        let value = text.folded
        return ["message was not sent", "message wasn't sent", "message could not be sent", "failed to send your message",
                "couldn't send your message", "mesaj gonderilemedi", "mesajin gonderilemedi", "mesaj gonderilmedi"].contains(where: value.contains)
    }

    private static func matches(_ pattern: String, _ text: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let s = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: s.length)).map { match in
            (0..<match.numberOfRanges).map { match.range(at: $0).location == NSNotFound ? "" : s.substring(with: match.range(at: $0)) }
        }
    }
    private static func resetDate(in s: String, now: Date, calendar: Calendar) -> Date? {
        // Parse only the reset clause: a "5-hour usage limit" names a window, not a countdown.
        let numUnit = #"(\d+)\s*(hours?|hrs?|minutes?|mins?|seconds?|secs?|days?|saat|dakika|saniye|gun|dk|sa|h|m|s)\b"#
        for pattern in [#"(?:try again in|resets? in|available again in|retry in)\s+([^.;\n]+)"#,
                        #"((?:\d+\s*(?:saat|dakika|saniye|gun|dk|sa)\s*(?:(?:ve|,)\s*)?)+)\s*sonra"#] {
            guard let part = matches(pattern, s).last?.last else { continue }
            let units = matches(numUnit, part)
            var seconds: Double = 0
            for u in units {
                guard let n = Double(u[1]) else { continue }
                let unit = u[2]
                let factor: Double
                if unit.hasPrefix("day") || unit == "gun" { factor = 86400 }
                else if unit.hasPrefix("h") || unit == "saat" || unit == "sa" { factor = 3600 }
                else if unit.hasPrefix("m") || unit == "dk" || unit == "dakika" { factor = 60 }
                else { factor = 1 }
                seconds += n * factor
            }
            if seconds > 0 { return now.addingTimeInterval(seconds) }
        }

        // For a named date/time zone an unsupported format stays unknown rather than guessing tomorrow.
        if let iso = matches(#"\b(\d{4}-\d\d-\d\dt\d\d:\d\d:\d\d(?:z|[+-]\d\d:\d\d))\b"#, s).first?.last,
           let d = ISO8601DateFormatter().date(from: iso.uppercased()), d > now { return d }
        let dated = #"\b(mon(day)?|tue(sday)?|wed(nesday)?|thu(rsday)?|fri(day)?|sat(urday)?|sun(day)?|jan(uary)?|feb(ruary)?|mar(ch)?|apr(il)?|may|jun(e)?|jul(y)?|aug(ust)?|sep(t(ember)?)?|oct(ober)?|nov(ember)?|dec(ember)?|pazartesi|sali|carsamba|persembe|cuma(rtesi)?|pazar|ocak|subat|mart|nisan|mayis|haziran|temmuz|agustos|eylul|ekim|kasim|aralik|utc|gmt|pst|pdt|est|edt|cet|cest|trt)\b|\d+[-/]\d+|\d{1,2}\.\d{1,2}\.\d{2,4}"#
        guard matches(dated, s).isEmpty,
              let time = matches(#"\b(\d{1,2}):(\d{2})\s*(am|pm)?\b"#, s).last,
              var hour = Int(time[1]), let minute = Int(time[2]), minute < 60 else { return nil }
        if !time[3].isEmpty {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (time[3] == "pm" ? 12 : 0)
        }
        guard hour < 24 else { return nil }
        let today = calendar.startOfDay(for: now)
        let tomorrow = s.contains("tomorrow") || s.contains("yarin")
        guard let day = calendar.date(byAdding: .day, value: tomorrow ? 1 : 0, to: today),
              let d = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { return nil }
        if d > now { return d }
        if s.contains("today") || s.contains("bugun") { return nil }
        return calendar.date(byAdding: .day, value: 1, to: d)
    }
}
