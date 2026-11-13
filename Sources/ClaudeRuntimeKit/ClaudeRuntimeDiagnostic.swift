import Foundation

/// A preserved diagnostic for a Claude stream line that the semantic lane could
/// not fully consume (Program A; ClaudeRuntimeCore).
///
/// Diagnostics are counted by a STABLE `fingerprint` (invariant to variable
/// payload content), redacted by key, and never carry secrets in `summary`.
/// They are diagnostic attachments only — never canonical transcript content
/// and never auto-converted to user-facing errors (controller policy).
public struct ClaudeRuntimeDiagnostic: Sendable {
	public enum Kind: String, Sendable {
		case unknownEvent
		case malformedKnownEvent
		case malformedToolInput
		case malformedLine
	}

	public let kind: Kind
	/// Stable across payloads that differ only in variable content, so counting
	/// groups like events together.
	public let fingerprint: String
	/// Human-readable, redacted-by-construction (derived from identity, never
	/// from payload values).
	public let summary: String
	/// Structurally redacted parsed payload, or nil when there is no JSON object
	/// to redact (malformed line / malformed tool-input buffer).
	private let redactedJSONData: Data?
	public var redactedPayload: [String: Any]? {
		guard let redactedJSONData else { return nil }
		return (try? JSONSerialization.jsonObject(with: redactedJSONData)) as? [String: Any]
	}
	public let rawByteCount: Int

	/// The serialized size of the retained redacted payload, 0 when there is none.
	var redactedPayloadByteCount: Int { redactedJSONData?.count ?? 0 }

	/// A copy that keeps identity, summary and size but drops the payload.
	func withoutPayload() -> ClaudeRuntimeDiagnostic {
		ClaudeRuntimeDiagnostic(kind: kind, fingerprint: fingerprint, summary: summary,
								redactedPayload: nil, rawByteCount: rawByteCount)
	}

	private init(kind: Kind, fingerprint: String, summary: String, redactedPayload: [String: Any]?, rawByteCount: Int) {
		self.kind = kind
		self.fingerprint = fingerprint
		self.summary = summary
		self.redactedJSONData = redactedPayload.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
		self.rawByteCount = rawByteCount
	}

	// MARK: - Factories

	/// Longest wire-controlled string embedded in a fingerprint or summary, in
	/// UTF-8 bytes. The type, subtype and detail come from the CLI and can be
	/// arbitrarily long; a byte bound (not a Character count, which one grapheme
	/// with many combining marks defeats) is what bounds the counts map's memory.
	public static let maxEmbeddedStringLength = 128

	static func bounded(_ value: String) -> String {
		guard value.utf8.count > maxEmbeddedStringLength else { return value }
		var kept = String.UnicodeScalarView()
		var bytes = 0
		for scalar in value.unicodeScalars {
			let width = String(scalar).utf8.count
			guard bytes + width <= maxEmbeddedStringLength else { break }
			kept.append(scalar)
			bytes += width
		}
		return String(kept) + "…"
	}

	public static func unknownEvent(from envelope: ClaudeEventEnvelope) -> ClaudeRuntimeDiagnostic {
		let type = bounded(envelope.type ?? "<none>")
		let subtype = bounded(envelope.subtype ?? "<none>")
		return ClaudeRuntimeDiagnostic(
			kind: .unknownEvent,
			fingerprint: "unknownEvent|type=\(type)|subtype=\(subtype)",
			summary: "Unknown Claude event (type=\(type), subtype=\(subtype))",
			redactedPayload: makeRedactedPayload(from: envelope),
			rawByteCount: envelope.rawBytes.count
		)
	}

	public static func malformedKnownEvent(
		from envelope: ClaudeEventEnvelope,
		detail rawDetail: String
	) -> ClaudeRuntimeDiagnostic {
		let type = bounded(envelope.type ?? "<none>")
		let detail = bounded(rawDetail)
		return ClaudeRuntimeDiagnostic(
			kind: .malformedKnownEvent,
			fingerprint: "malformedKnownEvent|type=\(type)|detail=\(detail)",
			summary: "Malformed \(type) event: \(detail)",
			redactedPayload: makeRedactedPayload(from: envelope),
			rawByteCount: envelope.rawBytes.count
		)
	}

	public static func malformedLine(from envelope: ClaudeEventEnvelope) -> ClaudeRuntimeDiagnostic {
		ClaudeRuntimeDiagnostic(
			kind: .malformedLine,
			fingerprint: "malformedLine",
			summary: "Malformed (non-JSON-object) line (\(envelope.rawBytes.count) bytes)",
			redactedPayload: nil,
			rawByteCount: envelope.rawBytes.count
		)
	}

	public static func malformedToolInput(
		messageID: String?,
		blockIndex: Int?,
		rawBuffer: String
	) -> ClaudeRuntimeDiagnostic {
		let byteCount = rawBuffer.utf8.count
		let message = messageID ?? "?"
		let block = blockIndex.map(String.init) ?? "?"
		// The raw buffer is malformed partial JSON and may contain secrets, so it
		// is NEVER placed in the summary or sample — only its size is recorded.
		return ClaudeRuntimeDiagnostic(
			kind: .malformedToolInput,
			fingerprint: "malformedToolInput",
			summary: "Malformed tool input (\(byteCount) bytes, message=\(message), block=\(block))",
			redactedPayload: nil,
			rawByteCount: byteCount
		)
	}

	private static func makeRedactedPayload(from envelope: ClaudeEventEnvelope) -> [String: Any]? {
		guard let json = envelope.json else { return nil }
		return ClaudeCredentialRedactor.redact(json) as? [String: Any]
	}
}

/// Bounded, redacted store of runtime diagnostics owned by the controller.
///
/// Counts are complete (keyed by the fingerprint, which is low-cardinality for
/// a well-behaved CLI); samples are bounded to `maxSamples` distinct
/// fingerprints, first-seen. Fingerprints embed wire-controlled strings, so the
/// number of distinct keys is capped at `maxFingerprints`: later new
/// fingerprints are counted under `overflowFingerprint`. A sample whose
/// redacted payload exceeds `maxSamplePayloadBytes` is kept without it. The
/// store lives outside the transcript/persistence path entirely.
public struct ClaudeRuntimeDiagnosticAccumulator: Sendable {
	public static let defaultMaxFingerprints = 256
	public static let overflowFingerprint = "overflow"
	public static let maxSamplePayloadBytes = 64 * 1024

	public let maxSamples: Int
	public let maxFingerprints: Int
	public private(set) var totalCount = 0
	public private(set) var countsByFingerprint: [String: Int] = [:]
	public private(set) var samples: [ClaudeRuntimeDiagnostic] = []
	private var sampledFingerprints: Set<String> = []

	public init(maxSamples: Int = 32, maxFingerprints: Int = defaultMaxFingerprints) {
		self.maxSamples = maxSamples
		self.maxFingerprints = maxFingerprints
	}

	public mutating func record(_ diagnostic: ClaudeRuntimeDiagnostic) {
		totalCount += 1
		let isKnown = countsByFingerprint[diagnostic.fingerprint] != nil
		let key = isKnown || countsByFingerprint.count < maxFingerprints
			? diagnostic.fingerprint : Self.overflowFingerprint
		countsByFingerprint[key, default: 0] += 1
		guard !sampledFingerprints.contains(diagnostic.fingerprint),
			samples.count < maxSamples else {
			return
		}
		sampledFingerprints.insert(diagnostic.fingerprint)
		samples.append(diagnostic.redactedPayloadByteCount > Self.maxSamplePayloadBytes
			? diagnostic.withoutPayload() : diagnostic)
	}

	public func count(for fingerprint: String) -> Int {
		countsByFingerprint[fingerprint] ?? 0
	}
}
