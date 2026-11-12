import Foundation

/// Cache-aware Claude token breakdown (Slice 4a, ClaudeRuntimeCore).
///
/// The full four-field breakdown lives on the normalized lane only. The
/// provider-neutral `AIStreamResult` continues to carry the pre-summed aggregate
/// (`contextUsedTokens`) and is deliberately NOT widened — widening a shared
/// carrier for one provider's needs would create cross-provider work with no
/// consumer.
public struct ClaudeUsageBreakdown: Equatable, Sendable {
	public let inputTokens: Int
	public let outputTokens: Int
	public let cacheCreationInputTokens: Int
	public let cacheReadInputTokens: Int

	/// Upper bound of a plausible token count. Usage arrives from the CLI wire
	/// and is untrusted: an `Int.max` count would overflow the sums below.
	/// Matches `OpenCodeJSONNumberPolicy.maxUsageTokenCount`.
	public static let maxTokenCount = 1_000_000_000_000

	/// Returns `value` when it is within the semantic token-count domain
	/// (at most ``maxTokenCount``), else `nil` so the caller treats it as
	/// unknown. Negative values pass through; the initializer clamps them to 0.
	public static func boundedTokenCount(_ value: Int?) -> Int? {
		guard let value, value <= maxTokenCount else { return nil }
		return value
	}

	public static let zero = ClaudeUsageBreakdown(
		inputTokens: 0, outputTokens: 0,
		cacheCreationInputTokens: 0, cacheReadInputTokens: 0
	)

	public init(
		inputTokens: Int,
		outputTokens: Int,
		cacheCreationInputTokens: Int,
		cacheReadInputTokens: Int
	) {
		self.inputTokens = Self.clamped(inputTokens)
		self.outputTokens = Self.clamped(outputTokens)
		self.cacheCreationInputTokens = Self.clamped(cacheCreationInputTokens)
		self.cacheReadInputTokens = Self.clamped(cacheReadInputTokens)
	}

	/// Clamps to `0...maxTokenCount`, so every sum of stored fields fits in Int.
	private static func clamped(_ value: Int) -> Int {
		min(max(0, value), maxTokenCount)
	}

	/// Tokens occupying the context window. Mirrors the translator's existing
	/// derivation exactly: input + cache-read + cache-creation, output EXCLUDED.
	/// Changing this changes observable behavior — it is pinned by
	/// `ClaudeUsageAccountingCharacterizationTests.testContextUsedExcludesOutputTokens`.
	public var contextUsedTokens: Int {
		inputTokens + cacheReadInputTokens + cacheCreationInputTokens
	}

	public func adding(_ other: ClaudeUsageBreakdown) -> ClaudeUsageBreakdown {
		ClaudeUsageBreakdown(
			inputTokens: inputTokens + other.inputTokens,
			outputTokens: outputTokens + other.outputTokens,
			cacheCreationInputTokens: cacheCreationInputTokens + other.cacheCreationInputTokens,
			cacheReadInputTokens: cacheReadInputTokens + other.cacheReadInputTokens
		)
	}
}
