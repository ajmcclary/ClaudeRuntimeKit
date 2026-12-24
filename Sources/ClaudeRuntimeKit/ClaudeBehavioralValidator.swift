import Foundation

// Only the `initialize` response and the permission-mode round trip are checked because
// nothing else exists yet. `session_id` and the capability list first appear in
// `system/init`, which the CLI emits after a user message begins. Requiring either would
// deadlock a fresh launch or reject every one.

/// Which protocol check failed.
public enum ClaudeBehavioralValidationFailure: Hashable, Sendable {
	/// The `initialize` control response was not well formed.
	case initializeNotWellFormed
	/// The existing `set_permission_mode` control request did not round-trip.
	case permissionModeRoundTripFailed
}

/// The result of checking a child process after `initialize`.
public enum ClaudeBehavioralValidationOutcome: Hashable, Sendable {
	/// Validation has not run. Every enforcing stage rejects this in the post-initialize
	/// decision.
	case notPerformed
	/// Both protocol checks succeeded. This shows the protocol is live. It is not evidence
	/// that resume, interrupt or any other capability works.
	case passed
	/// A check failed. The value is the first failure.
	case failed(ClaudeBehavioralValidationFailure)
}

/// Turns the host's post-initialize observations into a validation outcome.
///
/// The host performs the control requests and passes in what it already observed. The
/// validator sends nothing and never waits.
public enum ClaudeBehavioralValidator {
	/// Combines the two protocol checks into one outcome.
	///
	/// A malformed `initialize` response is reported ahead of a failed permission round trip.
	/// If either check was never attempted, use
	/// ``ClaudeBehavioralValidationOutcome/notPerformed`` instead of passing `false`.
	///
	/// - Parameters:
	///   - initializeResponseWellFormed: whether the `initialize` control response —
	///     the frame actually available pre-turn — parsed and is structurally sound.
	///   - permissionModeRoundTripSucceeded: whether the existing post-initialize
	///     `set_permission_mode` control request round-tripped.
	public static func validate(
		initializeResponseWellFormed: Bool,
		permissionModeRoundTripSucceeded: Bool
	) -> ClaudeBehavioralValidationOutcome {
		guard initializeResponseWellFormed else { return .failed(.initializeNotWellFormed) }
		guard permissionModeRoundTripSucceeded else { return .failed(.permissionModeRoundTripFailed) }
		return .passed
	}
}
