import Foundation

// The host reads its override layers, because each one reads app state this package must not.
// What lives here is the ordering between them and the fail-safe for a malformed value.

/// How strictly admission findings are enforced, from least to most strict.
///
/// The stage changes the decision and never the assessment. Every stage after
/// ``observeOnly`` is an *enforcing* stage and rejects any runtime that is not certified.
/// Stages are ordered, so `stage >= .enforceKnownBad` tests for enforcement.
public enum ClaudeAdmissionEnforcementStage: Int, Hashable, Sendable, CaseIterable, Comparable {
	/// Always returns ``ClaudeAdmissionDecision/admitUnrestricted``, even for a known-bad or
	/// unidentified runtime. Use the assessment to record what enforcement would act on.
	case observeOnly = 0
	/// Rejects everything but a bound runtime in a supported or limited family with certified
	/// interrupt support. Admitted runtimes are unrestricted.
	///
	/// Despite the name, this rejects more than known-bad runtimes: an uncertified binary or
	/// launch profile, an ambiguous identity and an external-only family are rejected too.
	/// After `initialize`, so is a missing validation outcome.
	case enforceKnownBad = 1
	/// Rejects the same runtimes as ``enforceKnownBad``, and admits the rest with only their
	/// certified capabilities. A limited family is reported as a limited admission.
	case enforceLimited = 2
	/// Adds rejection of a runtime whose post-initialize validation failed.
	case enforceAll = 3

	public static func < (lhs: ClaudeAdmissionEnforcementStage,
						   rhs: ClaudeAdmissionEnforcementStage) -> Bool {
		lhs.rawValue < rhs.rawValue
	}

	/// Parses a stage from a stored override, such as a user default or a managed setting.
	///
	/// Accepts the exact case name or the raw value `0` through `3`, ignoring surrounding
	/// whitespace. Names are case-sensitive. Anything else returns `nil`.
	///
	/// Report `nil` as ``ClaudeEnforcementOverride/malformed``. Reserve
	/// ``ClaudeEnforcementOverride/absent`` for a value that was never set.
	public init?(overrideValue raw: String) {
		let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		switch trimmed {
		case "observeOnly", "0": self = .observeOnly
		case "enforceKnownBad", "1": self = .enforceKnownBad
		case "enforceLimited", "2": self = .enforceLimited
		case "enforceAll", "3": self = .enforceAll
		default: return nil
		}
	}
}

/// What the host found when it read one override layer.
///
/// Keep ``absent`` and ``malformed`` distinct. An absent layer yields to the next one, while a
/// malformed layer ends resolution at ``ClaudeAdmissionEnforcementStage/observeOnly``.
public enum ClaudeEnforcementOverride: Hashable, Sendable {
	/// The layer was not set. Follows precedence — yield to the next layer.
	case absent
	/// The layer was set to a recognized stage.
	case valid(ClaudeAdmissionEnforcementStage)
	/// The layer was set to something unparseable (garbage, out-of-range, or the
	/// wrong type — e.g. a boolean). Resolves fail-safe to `.observeOnly`.
	case malformed
}

/// Picks the enforcement stage from a host's configuration layers.
public enum ClaudeAdmissionEnforcementResolution {
	/// Returns the stage set by the highest-precedence layer.
	///
	/// The first override that is not ``ClaudeEnforcementOverride/absent`` decides. A malformed
	/// override resolves to ``ClaudeAdmissionEnforcementStage/observeOnly`` without consulting
	/// lower layers.
	///
	/// - Important: That fail-safe favors availability. A malformed override turns enforcement
	///   off, even when `buildTimeShipping` enforces, so surface it to whoever set the value.
	///
	/// - Parameters:
	///   - debug: A developer override, consulted first. Pass `.absent` in release builds.
	///   - managed: An administrator or rollback override, consulted second.
	///   - buildTimeShipping: The stage the host ships with, used when both are absent.
	/// - Returns: The stage to pass to ``ClaudeAdmissionCoordinator``.
	public static func resolve(
		debug: ClaudeEnforcementOverride,
		managed: ClaudeEnforcementOverride,
		buildTimeShipping: ClaudeAdmissionEnforcementStage
	) -> ClaudeAdmissionEnforcementStage {
		for override in [debug, managed] {
			switch override {
			case .absent:
				continue
			case .valid(let stage):
				return stage
			case .malformed:
				return .observeOnly
			}
		}
		return buildTimeShipping
	}
}
