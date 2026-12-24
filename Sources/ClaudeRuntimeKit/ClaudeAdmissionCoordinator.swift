import Foundation

// Implementation notes. The caller-facing contract is on `ClaudeAdmissionCoordinator`.
//
// Admission binds on exact identity because nothing else is observable before the first
// turn. A behavior key needs the capabilities reported by `system/init`, which the CLI
// emits only after a user message begins, and the flag set printed by `claude --help`,
// which would take a second process. A runtime that matches no certified identity is
// therefore never given an inferred key and never admitted on version similarity.
//
// This type is the only place that decides what a classification means. Consumers act on
// the decision and must not rebuild it from the classification.

// MARK: - Phase inputs (structural resolved/unresolvable pairing)

/// The evidence a host has before it starts the CLI.
///
/// Neither case carries a CLI version or a behavior key. Admission never uses the version,
/// and a behavior key cannot be observed until a turn has begun.
public enum ClaudePrelaunchQuery: Sendable {
	/// The host identified the executable and classified the launch it is about to make.
	///
	/// `launchProfileKey` must describe the launch that will actually happen. The package
	/// cannot check that claim.
	case resolved(identity: ClaudeRuntimeIdentity, launchProfileKey: ClaudeLaunchProfileKey)
	/// The host could not identify the executable, so there is nothing to match.
	case unresolvable(ClaudeRuntimeUnresolvableReason)
}

/// The evidence a host has after the CLI answers `initialize` and before the first user
/// message.
///
/// This adds the outcome of ``ClaudeBehavioralValidator`` to the pre-launch evidence. There
/// is still no behavior key at this point.
public enum ClaudePostInitializeQuery: Sendable {
	/// The running child's identity and launch profile, plus its validation outcome.
	///
	/// Pass the same identity and key that were evaluated before launch. Pass
	/// ``ClaudeBehavioralValidationOutcome/notPerformed`` if validation did not run; every
	/// enforcing stage rejects it.
	case resolved(identity: ClaudeRuntimeIdentity, launchProfileKey: ClaudeLaunchProfileKey,
				  validation: ClaudeBehavioralValidationOutcome)
	/// The host could not identify the executable, so there is nothing to match.
	case unresolvable(ClaudeRuntimeUnresolvableReason)
}

// MARK: - Per-capability projection

/// The capabilities a certified family allows a host to offer.
///
/// The coordinator only reports these values. The host applies them, for example by hiding
/// a resume action when ``resume`` is `false`. Interrupt support is absent because it is a
/// precondition for admission: without it, an enforcing stage rejects the runtime.
public struct ClaudeOfferedCapabilities: Hashable, Sendable {
	/// Model names copied from the family record. Empty means the record names none.
	public let models: [String]
	/// Effort levels copied from the family record. Empty means the record names none.
	public let effortLevels: [String]
	/// Whether structured output is certified for the family.
	public let structuredOutput: Bool
	/// Whether session resume is certified for the family.
	public let resume: Bool
	/// Whether the family record states that a permission-mode change round-trips. This is
	/// manifest data, not the result of validating the current process.
	public let permissionModeRoundTrip: Bool

	public init(models: [String], effortLevels: [String], structuredOutput: Bool,
				resume: Bool, permissionModeRoundTrip: Bool) {
		self.models = models
		self.effortLevels = effortLevels
		self.structuredOutput = structuredOutput
		self.resume = resume
		self.permissionModeRoundTrip = permissionModeRoundTrip
	}

	/// Offers nothing. Used in the assessment of every runtime without a usable certified
	/// family.
	public static let none = ClaudeOfferedCapabilities(
		models: [], effortLevels: [], structuredOutput: false,
		resume: false, permissionModeRoundTrip: false)

	/// Reduces a family record to what a host may offer.
	///
	/// An uncertified capability becomes `false`. The family's classification and interrupt
	/// state are ignored, so a projection on its own does not mean the runtime is admitted.
	public static func project(_ family: ClaudeManifestFamily) -> ClaudeOfferedCapabilities {
		ClaudeOfferedCapabilities(
			models: family.capabilities.models,
			effortLevels: family.capabilities.effortLevels,
			structuredOutput: family.capabilities.structuredOutput.state == .certified,
			resume: family.capabilities.resume.state == .certified,
			permissionModeRoundTrip: family.capabilities.permissionModeRoundTrip)
	}
}

// MARK: - Classification, assessment, decision

/// What the manifest says about a runtime, independent of the enforcement stage.
///
/// A classification is a finding, not an instruction. Act on ``ClaudeAdmissionDecision`` and
/// use the classification for logging and telemetry. In particular, ``fullyCertified`` does
/// not imply admission: uncertified interrupt support or missing validation still rejects.
///
/// A runtime is *bound* when its binary digest and launch-profile key both equal one
/// ``ClaudeCertifiedIdentity`` in the manifest.
public enum ClaudeMatchedClassification: Hashable, Sendable {
	/// Bound to a family classified ``ClaudeFamilyClassification/supported``.
	case fullyCertified
	/// Bound to a family classified ``ClaudeFamilyClassification/limited``.
	case limitedBoundIdentity
	/// Bound to a family classified ``ClaudeFamilyClassification/externalOnly``.
	case externalOnlyBoundIdentity
	/// No certified identity has this exact pair of binary digest and launch-profile key.
	///
	/// The binary, the launch profile, or both may differ. The same binary launched with an
	/// uncertified profile lands here. It says the runtime is uncertified, not that it is
	/// broken.
	case behaviorUnavailable
	/// More than one family lists this exact identity.
	///
	/// ``ClaudeCompatibilityManifest/decode(from:)`` rejects such a manifest, so this can
	/// only come from one constructed in code. Family order never breaks the tie.
	case ambiguousBinding
	/// A known-bad rule matched. This takes precedence over every other result for a
	/// resolved identity. `reason` is the rule's text.
	case knownBad(reason: String)
	/// The host reported that it could not identify the executable.
	case unresolvable(ClaudeRuntimeUnresolvableReason)
}

/// The stage-independent findings behind a decision, intended for telemetry.
///
/// The same evidence gives the same assessment at every stage, so a host in
/// ``ClaudeAdmissionEnforcementStage/observeOnly`` can record what enforcement would act on.
public struct ClaudeAdmissionAssessment: Hashable, Sendable {
	/// How the manifest classifies the runtime.
	public let classification: ClaudeMatchedClassification
	/// The bound family's interrupt state. It is ``ClaudeCapabilityState/uncertified`` when
	/// no single family is bound or a known-bad rule matched.
	public let interrupt: ClaudeCapabilityState
	/// The bound family's capabilities, or ``ClaudeOfferedCapabilities/none``.
	///
	/// Do not apply this value as policy. ``ClaudeAdmissionDecision/admitUnrestricted`` means
	/// the requested behavior stands even when this projection is narrower.
	public let offered: ClaudeOfferedCapabilities
	/// The bound family's limitation text, or the matching rule's reason for a known-bad
	/// runtime. Otherwise empty.
	///
	/// A supported family can have limitations too.
	/// ``ClaudeAdmissionDecision/admitFull(_:)`` does not carry them, so read them here.
	public let limitations: [String]

	public init(classification: ClaudeMatchedClassification, interrupt: ClaudeCapabilityState,
				offered: ClaudeOfferedCapabilities, limitations: [String]) {
		self.classification = classification
		self.interrupt = interrupt
		self.offered = offered
		self.limitations = limitations
	}
}

/// Why an admission is limited.
public enum ClaudeLimitedAdmissionReason: Hashable, Sendable {
	/// The runtime is bound to a family classified ``ClaudeFamilyClassification/limited``.
	case limitedClassification
}

/// Why embedded admission was refused.
///
/// Every reason except ``validationFailed(_:)`` applies from
/// ``ClaudeAdmissionEnforcementStage/enforceKnownBad`` upward. Only one reason is reported:
/// classification is checked first, then interrupt support, then validation.
public enum ClaudeAdmissionRejectReason: Hashable, Sendable {
	/// A known-bad rule matched. The value is the rule's reason text.
	case knownBad(String)
	/// The executable could not be identified. Fixing resolution and evaluating again may
	/// change the result.
	case unresolvableIdentity(ClaudeRuntimeUnresolvableReason)
	/// The runtime is certified only for use outside the host.
	case externalOnly
	/// The runtime is bound to a supported or limited family whose interrupt support is
	/// uncertified.
	case uncertifiedInterrupt
	/// The binary and launch profile are not certified together.
	///
	/// Retrying the same launch cannot help. Use a certified launch profile, or a manifest
	/// that certifies this one.
	case behaviorUnavailable
	/// More than one family lists this identity. The manifest needs correcting.
	case ambiguousBinding
	/// A post-initialize decision was requested without a validation outcome.
	case validationNotPerformed
	/// Validation ran and failed. Reported only at
	/// ``ClaudeAdmissionEnforcementStage/enforceAll``.
	case validationFailed(ClaudeBehavioralValidationFailure)
}

/// What the host must do with the runtime at the requested stage.
///
/// The package starts, restricts and stops nothing. The host carries out the decision.
public enum ClaudeAdmissionDecision: Hashable, Sendable {
	/// Proceed with the behavior the host asked for and add no restrictions.
	///
	/// This is the only result of ``ClaudeAdmissionEnforcementStage/observeOnly``, even for a
	/// known-bad runtime, so it is not evidence of certification. It is also how
	/// ``ClaudeAdmissionEnforcementStage/enforceKnownBad`` admits.
	case admitUnrestricted
	/// Proceed, offering only these capabilities. Returned from
	/// ``ClaudeAdmissionEnforcementStage/enforceLimited`` upward for a supported family.
	case admitFull(ClaudeOfferedCapabilities)
	/// Proceed, offering only `offered`, and tell the user about `limitations`. Returned from
	/// ``ClaudeAdmissionEnforcementStage/enforceLimited`` upward for a limited family.
	///
	/// A decoded manifest always supplies at least one limitation. The list can be empty only
	/// for a manifest constructed in code.
	case admitLimited(reason: ClaudeLimitedAdmissionReason,
					  offered: ClaudeOfferedCapabilities, limitations: [String])
	/// Do not run this runtime embedded in the host.
	///
	/// Before launch, do not start the process. After `initialize`, send no user message and
	/// shut down the child the host already started. The decision does not restrict a CLI
	/// that the user runs outside the host.
	case reject(ClaudeAdmissionRejectReason)
}

/// A decision to act on, together with the assessment to record.
public struct ClaudeAdmissionEvaluation: Hashable, Sendable {
	/// Stage-independent findings for telemetry.
	public let assessment: ClaudeAdmissionAssessment
	/// The outcome for the requested stage. This is the value the host acts on.
	public let decision: ClaudeAdmissionDecision

	public init(assessment: ClaudeAdmissionAssessment, decision: ClaudeAdmissionDecision) {
		self.assessment = assessment
		self.decision = decision
	}
}

// MARK: - Coordinator

/// Decides whether a host may run a Claude Code CLI embedded, from evidence available before
/// the first turn.
///
/// Evaluate twice: call ``evaluatePrelaunch(_:stage:)`` before starting the process, then
/// ``evaluatePostInitialize(_:stage:)`` once it answers `initialize` and before sending a
/// user message. Only the second result is final.
///
/// Matching is exact. A runtime is certified only when its binary digest and launch-profile
/// key both equal one ``ClaudeCertifiedIdentity``. The CLI version is not an input, so two
/// launches of the same version, or even the same binary, can get different decisions. A new
/// CLI build stays uncertified until a manifest lists it.
///
/// Each evaluation has two parts. The assessment classifies the runtime and does not depend
/// on the stage. The decision applies the ``ClaudeAdmissionEnforcementStage`` and is what the
/// host acts on.
///
/// The coordinator is an immutable value. Its methods are synchronous, perform no I/O and
/// keep no state between calls, so it can be shared across tasks. The host owns the process
/// and everything done in response to a decision.
public struct ClaudeAdmissionCoordinator: Sendable {
	/// The manifest every evaluation is made against. To use a newer manifest, create a new
	/// coordinator and evaluate again.
	public let manifest: ClaudeCompatibilityManifest

	/// Creates a coordinator for a manifest.
	///
	/// - Parameter manifest: Normally the result of
	///   ``ClaudeCompatibilityManifest/decode(from:)``. Pass
	///   ``ClaudeCompatibilityManifest/empty`` when none is available; every enforcing stage
	///   then rejects every runtime.
	public init(manifest: ClaudeCompatibilityManifest) {
		self.manifest = manifest
	}

	// MARK: Pre-launch — provisional, no validation

	/// Evaluates a runtime before the host starts it.
	///
	/// An admission here is provisional: it permits the launch, not the first user message.
	/// Validation has not run yet and does not affect the result.
	///
	/// - Parameters:
	///   - query: The resolved identity and launch profile, or why resolution failed.
	///   - stage: The enforcement stage in effect, usually from
	///     ``ClaudeAdmissionEnforcementResolution``.
	/// - Returns: The decision for `stage` and the stage-independent assessment.
	public func evaluatePrelaunch(_ query: ClaudePrelaunchQuery,
								  stage: ClaudeAdmissionEnforcementStage) -> ClaudeAdmissionEvaluation {
		let assessment: ClaudeAdmissionAssessment
		switch query {
		case .unresolvable(let reason):
			assessment = Self.unresolvableAssessment(reason)
		case .resolved(let identity, let launchProfileKey):
			assessment = assessResolved(sha: identity.sha256, launchProfileKey: launchProfileKey)
		}
		return ClaudeAdmissionEvaluation(
			assessment: assessment,
			decision: decide(assessment, validation: .notPerformed, gateValidation: false, stage: stage))
	}

	// MARK: Post-initialize — final, with the validation gate

	/// Evaluates a running child after `initialize` and before the first user message.
	///
	/// This is the final decision. It repeats the pre-launch checks and, for a runtime that
	/// passes them, applies the validation outcome:
	///
	/// - `notPerformed` rejects at every enforcing stage.
	/// - `failed` rejects only at ``ClaudeAdmissionEnforcementStage/enforceAll``. Earlier
	///   stages admit without mentioning the failure, so record the outcome yourself.
	///
	/// - Parameters:
	///   - query: The same evidence as before launch, plus the validation outcome.
	///   - stage: The enforcement stage in effect. Use the stage used before launch.
	/// - Returns: The decision for `stage` and the stage-independent assessment.
	public func evaluatePostInitialize(_ query: ClaudePostInitializeQuery,
									   stage: ClaudeAdmissionEnforcementStage) -> ClaudeAdmissionEvaluation {
		let assessment: ClaudeAdmissionAssessment
		let validation: ClaudeBehavioralValidationOutcome
		switch query {
		case .unresolvable(let reason):
			assessment = Self.unresolvableAssessment(reason)
			validation = .notPerformed
		case .resolved(let identity, let launchProfileKey, let outcome):
			assessment = assessResolved(sha: identity.sha256, launchProfileKey: launchProfileKey)
			validation = outcome
		}
		return ClaudeAdmissionEvaluation(
			assessment: assessment,
			decision: decide(assessment, validation: validation, gateValidation: true, stage: stage))
	}

	/// Classifies a runtime without making a decision.
	///
	/// Uses only the binary digest and launch-profile key; the validation outcome is ignored.
	/// The evaluate methods already return this value as
	/// ``ClaudeAdmissionEvaluation/assessment``. When several known-bad rules match, the
	/// first in manifest order supplies the reason.
	public func assess(_ query: ClaudePostInitializeQuery) -> ClaudeAdmissionAssessment {
		switch query {
		case .unresolvable(let reason):
			return Self.unresolvableAssessment(reason)
		case .resolved(let identity, let launchProfileKey, _):
			return assessResolved(sha: identity.sha256, launchProfileKey: launchProfileKey)
		}
	}

	private func assessResolved(sha: ClaudeSHA256,
								launchProfileKey: ClaudeLaunchProfileKey) -> ClaudeAdmissionAssessment {
		// All families binding this exact identity. Uniqueness is enforced at decode,
		// but detect multiple matches defensively and fail closed (order-independent).
		let bindings = manifest.families.filter { candidate in
			candidate.certifiedIdentities.contains {
				$0.sha256 == sha && $0.launchProfileKey == launchProfileKey
			}
		}
		let boundFamily = bindings.count == 1 ? bindings.first : nil

		// Behaviour/certification axes are decidable only for a UNIQUE bound family;
		// they are typed, so the coordinator can never compare the wrong axis.
		let behaviorKey = boundFamily?.behaviorKey
		let certificationKey = boundFamily.map {
			ClaudeCertificationKey(input: ClaudeCertificationKeyInput(
				binarySHA256: sha, behaviorKey: $0.behaviorKey, launchProfileKey: launchProfileKey))
		}

		// Known-bad precedence.
		for rule in manifest.knownBadRules where Self.matches(
			rule.match, sha: sha, behavior: behaviorKey, certification: certificationKey) {
			return ClaudeAdmissionAssessment(
				classification: .knownBad(reason: rule.reason), interrupt: .uncertified,
				offered: .none, limitations: [rule.reason])
		}

		if bindings.count > 1 {
			return Self.simpleAssessment(.ambiguousBinding)
		}
		guard let family = boundFamily else {
			return Self.simpleAssessment(.behaviorUnavailable)
		}

		let interrupt = family.capabilities.interrupt.state
		let classification: ClaudeMatchedClassification
		switch family.classification {
		case .externalOnly: classification = .externalOnlyBoundIdentity
		case .limited: classification = .limitedBoundIdentity
		case .supported: classification = .fullyCertified
		}
		return ClaudeAdmissionAssessment(
			classification: classification, interrupt: interrupt,
			offered: ClaudeOfferedCapabilities.project(family), limitations: family.limitations)
	}

	private func decide(_ assessment: ClaudeAdmissionAssessment,
						validation: ClaudeBehavioralValidationOutcome,
						gateValidation: Bool,
						stage: ClaudeAdmissionEnforcementStage) -> ClaudeAdmissionDecision {
		// Stage 0 — inert: preserve the complete requested behaviour. The conservative
		// projection lives only in the assessment.
		if stage == .observeOnly { return .admitUnrestricted }

		switch assessment.classification {
		case .unresolvable(let reason):
			return .reject(.unresolvableIdentity(reason))
		case .knownBad(let reason):
			return .reject(.knownBad(reason))
		case .externalOnlyBoundIdentity:
			return .reject(.externalOnly)
		case .behaviorUnavailable:
			return .reject(.behaviorUnavailable)
		case .ambiguousBinding:
			return .reject(.ambiguousBinding)
		case .fullyCertified, .limitedBoundIdentity:
			if assessment.interrupt != .certified {
				return .reject(.uncertifiedInterrupt)
			}
			// Validation is a POST-INITIALIZE gate only. `.notPerformed` never satisfies the
			// final decision at stage ≥ 1; a KNOWN `.failed` is gated only at stage 3.
			if gateValidation {
				switch validation {
				case .notPerformed:
					return .reject(.validationNotPerformed)
				case .failed(let failure):
					if stage == .enforceAll { return .reject(.validationFailed(failure)) }
				case .passed:
					break
				}
			}
			if stage == .enforceKnownBad { return .admitUnrestricted }
			switch assessment.classification {
			case .fullyCertified:
				return .admitFull(assessment.offered)
			default: // .limitedBoundIdentity
				return .admitLimited(reason: .limitedClassification,
									 offered: assessment.offered, limitations: assessment.limitations)
			}
		}
	}

	private static func unresolvableAssessment(
		_ reason: ClaudeRuntimeUnresolvableReason
	) -> ClaudeAdmissionAssessment {
		simpleAssessment(.unresolvable(reason))
	}

	private static func simpleAssessment(
		_ classification: ClaudeMatchedClassification
	) -> ClaudeAdmissionAssessment {
		ClaudeAdmissionAssessment(classification: classification, interrupt: .uncertified,
								  offered: .none, limitations: [])
	}

	/// A behaviour/certification axis is decidable only for a unique bound identity;
	/// otherwise the digests are `nil` and only the SHA axis can match. Typed axes
	/// mean a rule authored for one axis can never match another.
	private static func matches(_ match: ClaudeKnownBadMatch, sha: ClaudeSHA256,
								behavior: ClaudeBehaviorKey?, certification: ClaudeCertificationKey?) -> Bool {
		switch match {
		case .sha256(let hash): return hash == sha
		case .behaviorKey(let key): return behavior == key
		case .certificationKey(let key): return certification == key
		}
	}
}

// MARK: - Durable cache tokens

// These tokens live beside the classification so that a consumer never has to switch over the
// cases to build its own, which would make it a second place that decides what a
// classification means. They differ from the case names on purpose: renaming a case must not
// change what a stored record means.

extension ClaudeMatchedClassification {
	/// A stable identifier for storing or logging this classification.
	///
	/// Use this instead of the case name, which may be renamed. Associated values are not
	/// included, so store a known-bad or unresolvable reason separately if you need it. The
	/// token does not record the enforcement stage or the decision.
	public var durableCacheToken: String {
		switch self {
		case .fullyCertified: return "exactCertified"
		case .limitedBoundIdentity: return "exactLimited"
		case .externalOnlyBoundIdentity: return "exactExternalOnly"
		case .behaviorUnavailable: return "noExactMatch"
		case .ambiguousBinding: return "ambiguousIdentity"
		case .knownBad: return "knownBadMatch"
		case .unresolvable: return "identityUnresolvable"
		}
	}
}

extension ClaudeBehavioralValidationOutcome {
	/// A stable identifier for storing or logging this outcome.
	///
	/// Which check failed is not included. Store the associated failure separately if you
	/// need it.
	public var durableCacheToken: String {
		switch self {
		case .notPerformed: return "notObserved"
		case .passed: return "observedPassed"
		case .failed: return "observedFailed"
		}
	}
}
