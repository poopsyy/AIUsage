import Foundation

/// Dollars per token for one speed of one model.
public struct TokenRates: Equatable, Sendable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    public var cacheWrite: Double
    /// Cache writes kept for 1 hour. Equal to the 5-minute rate when no separate price is published.
    public var cacheWrite1h: Double

    func scaled(by multiple: Double) -> TokenRates {
        TokenRates(input: input * multiple, output: output * multiple, cacheRead: cacheRead * multiple,
                   cacheWrite: cacheWrite * multiple, cacheWrite1h: cacheWrite1h * multiple)
    }
}

public enum UsageSpeed: String, Codable, Sendable {
    case standard, fast, ultrafast
}

/// A model's prices. Ported from t3code's usagePricing.ts (MIT).
public struct ModelRate: Equatable, Sendable {
    public struct SpeedRates: Equatable, Sendable {
        public var standard: TokenRates
        public var fast: TokenRates?
        public var ultrafast: TokenRates?
    }
    /// A request whose prompt is above `thresholdTokens` bills every token at this tier.
    public struct ContextTier: Equatable, Sendable {
        public var thresholdTokens: Int
        public var rates: SpeedRates
    }
    public var base: SpeedRates
    /// Sorted from the highest threshold down.
    public var contextTiers: [ContextTier]

    /// The rates for one request. A tier without the requested speed keeps the base tier's rate for that speed.
    public func rates(speed: UsageSpeed, promptTokens: Int) -> TokenRates {
        let tier = contextTiers.first(where: { promptTokens > $0.thresholdTokens })?.rates
        switch speed {
        case .standard: return tier?.standard ?? base.standard
        case .fast: return tier?.fast ?? base.fast ?? tier?.standard ?? base.standard
        case .ultrafast: return tier?.ultrafast ?? base.ultrafast ?? tier?.standard ?? base.standard
        }
    }
}

/// The bundled price table (`model-prices.json`, trimmed from LiteLLM by `scripts/update-prices.py`).
public struct ModelPrices: Sendable {
    public let models: [String: ModelRate]
    public let fetched: String?

    /// Bare family names are ambiguous across generations, and synthetic messages are never billed.
    static let unpriceable: Set<String> = ["<synthetic>", "synthetic", "opus", "sonnet", "haiku", "fable"]

    public static let empty = ModelPrices(models: [:], fetched: nil)

    public init(models: [String: ModelRate], fetched: String?) {
        self.models = models
        self.fetched = fetched
    }

    public init(data: Data) throws {
        guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = document["models"] as? [String: Any] else {
            throw UsageHistoryError("The price table is not in the expected format.")
        }
        var models: [String: ModelRate] = [:]
        for (name, raw) in entries {
            guard let entry = raw as? [String: Any], let rate = Self.rate(from: entry) else { continue }
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !key.isEmpty { models[key] = rate }
        }
        self.init(models: models, fetched: document["fetched"] as? String)
    }

    public static func load(from url: URL) throws -> ModelPrices {
        try ModelPrices(data: Data(contentsOf: url))
    }

    /// The table shipped inside the app. Empty, so every model shows as unpriced, if the file is missing.
    public static func bundled() -> ModelPrices {
        guard let url = bundledURL(), let prices = try? load(from: url) else { return .empty }
        return prices
    }

    /// Looks where the app and the command-line builds put SwiftPM's resource bundle.
    /// `Bundle.module` is avoided on purpose: it stops the process when the bundle is missing.
    static func bundledURL() -> URL? {
        let name = "AIUsage_UsageCore.bundle"
        var folders: [URL] = []
        if let resources = Bundle.main.resourceURL { folders.append(resources) }
        folders.append(Bundle.main.bundleURL)
        if let executable = Bundle.main.executableURL?.deletingLastPathComponent() { folders.append(executable) }
        for folder in folders {
            let bundle = folder.appendingPathComponent(name, isDirectory: true)
            for file in ["model-prices.json", "Contents/Resources/model-prices.json"] {
                let url = bundle.appendingPathComponent(file)
                if FileManager.default.isReadableFile(atPath: url.path) { return url }
            }
        }
        return nil
    }

    /// Lowercase, trim, drop a bracketed variant such as `[1m]`, skip unpriceable names, then match exactly.
    public func rate(for model: String) -> ModelRate? {
        var key = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let bracket = key.firstIndex(of: "[") { key = String(key[..<bracket]) }
        let bareName = key.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? key
        if bareName.isEmpty || Self.unpriceable.contains(bareName) { return nil }
        return models[key]
    }

    // MARK: Reading LiteLLM's field names

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// Missing cache prices fall back to the input price (or keep the standard tier's ratio to it),
    /// and a missing 1-hour write price falls back to the 5-minute one.
    private static func tokenRates(_ entry: [String: Any], suffix: String, standard: TokenRates? = nil, outputFallback: Double? = nil) -> TokenRates? {
        guard let input = number(entry["input_cost_per_token\(suffix)"]),
              let output = number(entry["output_cost_per_token\(suffix)"]) ?? outputFallback else { return nil }
        func cache(_ name: String, _ field: KeyPath<TokenRates, Double>, fallback: Double) -> Double {
            if let value = number(entry["\(name)\(suffix)"]) { return value }
            if let standard, standard.input > 0 { return standard[keyPath: field] / standard.input * input }
            return fallback
        }
        let cacheWrite = cache("cache_creation_input_token_cost", \.cacheWrite, fallback: input)
        return TokenRates(
            input: input,
            output: output,
            cacheRead: cache("cache_read_input_token_cost", \.cacheRead, fallback: input),
            cacheWrite: cacheWrite,
            cacheWrite1h: cache("cache_creation_input_token_cost_above_1hr", \.cacheWrite1h, fallback: cacheWrite)
        )
    }

    private static func speedRates(_ entry: [String: Any], standard: TokenRates, suffix: String = "") -> ModelRate.SpeedRates {
        let multiple = number(entry["fast_multiplier"]).flatMap { $0 > 0 ? $0 : nil }
        return ModelRate.SpeedRates(
            standard: standard,
            fast: multiple.map { standard.scaled(by: $0) } ?? tokenRates(entry, suffix: "\(suffix)_priority", standard: standard),
            ultrafast: tokenRates(entry, suffix: "\(suffix)_ultrafast", standard: standard)
        )
    }

    static func rate(from entry: [String: Any]) -> ModelRate? {
        guard let standard = tokenRates(entry, suffix: "") else { return nil }
        var thresholds = Set<Int>()
        for key in entry.keys {
            guard key.hasPrefix("input_cost_per_token_above_") else { continue }
            var rest = key.dropFirst("input_cost_per_token_above_".count)
            for ending in ["_priority", "_ultrafast"] where rest.hasSuffix(ending) { rest = rest.dropLast(ending.count) }
            guard rest.hasSuffix("k_tokens") else { continue }
            let digits = rest.dropLast("k_tokens".count)
            if (1...7).contains(digits.count), digits.allSatisfy(\.isASCII), let thousands = Int(digits) { thresholds.insert(thousands) }
        }
        let tiers = thresholds.sorted(by: >).map { thousands -> ModelRate.ContextTier in
            let suffix = "_above_\(thousands)k_tokens"
            let tierStandard = tokenRates(entry, suffix: suffix, standard: standard, outputFallback: standard.output) ?? standard
            return ModelRate.ContextTier(thresholdTokens: thousands * 1000, rates: speedRates(entry, standard: tierStandard, suffix: suffix))
        }
        return ModelRate(base: speedRates(entry, standard: standard), contextTiers: tiers)
    }
}
