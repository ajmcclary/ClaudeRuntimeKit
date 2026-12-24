import Foundation

// Strict manifest values and their fail-closed decoder. The decoder takes `Data` and never
// touches `Bundle` or `FileManager`: the host owns where the manifest is stored, and this
// package owns what a valid one looks like.

// MARK: - Bounded manifest vocabularies

/// How a manifest rates a certified family. Raw values are the manifest's spellings.
public enum ClaudeFamilyClassification: String, Hashable, Sendable, CaseIterable {
	/// May run embedded with the family's certified capabilities.
	case supported
	/// May run embedded, but the user should be told about the family's limitations.
	case limited
	/// Must not run embedded. The user may still run it outside the host.
	case externalOnly = "external-only"
}

/// Whether evidence supports a capability. Raw values are the manifest's spellings.
public enum ClaudeCapabilityState: String, Hashable, Sendable, CaseIterable {
	/// The capability was tested and may be offered.
	case certified
	/// There is no accepted evidence. This does not mean the capability is known to fail.
	case uncertified
}

/// How interrupt support was tested. The decoder rejects any other method.
public enum ClaudeInterruptMethod: String, Hashable, Sendable, CaseIterable {
	/// A turn was interrupted while it was in progress and the abort was observed.
	case inFlightCanary = "in-flight-canary"
}

/// The stream fields that showed an interrupt had taken effect.
///
/// There is deliberately no `result.aborted` case: the CLI has no such field, so a check
/// against it could never succeed.
public enum ClaudeAbortSignal: String, Hashable, Sendable, CaseIterable {
	/// An `assistant` event with `aborted` set to `true`.
	case assistantAborted = "assistant.aborted==true"
	/// A `result` event whose `terminal_reason` is `aborted_streaming`.
	case resultTerminalReasonAbortedStreaming = "result.terminal_reason==aborted_streaming"
}

// MARK: - Capability records

/// A capability's certification state and the evidence recorded for it.
public struct ClaudeCapabilityEvidence: Hashable, Sendable {
	/// Whether the capability is certified.
	public let state: ClaudeCapabilityState
	/// A free-form evidence reference. It may be empty and does not affect admission.
	public let evidence: String

	public init(state: ClaudeCapabilityState, evidence: String) {
		self.state = state
		self.evidence = evidence
	}
}

/// A family's interrupt certification.
public struct ClaudeInterruptCapability: Hashable, Sendable {
	/// Whether interrupt support is certified. Enforcing stages reject a family for which it
	/// is not. This is the only field here that affects admission.
	public let state: ClaudeCapabilityState
	/// How interrupt support was tested.
	public let method: ClaudeInterruptMethod
	/// The abort signals recorded for the test. A decoded manifest always has both.
	public let abortSignals: Set<ClaudeAbortSignal>
	/// A free-form evidence reference. A decoded manifest never has an empty one.
	public let evidence: String

	public init(state: ClaudeCapabilityState, method: ClaudeInterruptMethod,
				abortSignals: Set<ClaudeAbortSignal>, evidence: String) {
		self.state = state
		self.method = method
		self.abortSignals = abortSignals
		self.evidence = evidence
	}
}

/// The capabilities recorded for a family.
///
/// ``ClaudeOfferedCapabilities/project(_:)`` reduces this record to what a host may offer.
public struct ClaudeFamilyCapabilities: Hashable, Sendable {
	/// Certified model names. May be empty.
	public let models: [String]
	/// Certified effort levels. May be empty.
	public let effortLevels: [String]
	/// Certification of structured output.
	public let structuredOutput: ClaudeCapabilityEvidence
	/// Certification of session resume.
	public let resume: ClaudeCapabilityEvidence
	/// Certification of interrupting a turn in progress, which embedded admission requires.
	public let interrupt: ClaudeInterruptCapability
	/// Whether changing the permission mode was confirmed to round-trip.
	public let permissionModeRoundTrip: Bool

	public init(models: [String], effortLevels: [String],
				structuredOutput: ClaudeCapabilityEvidence, resume: ClaudeCapabilityEvidence,
				interrupt: ClaudeInterruptCapability, permissionModeRoundTrip: Bool) {
		self.models = models
		self.effortLevels = effortLevels
		self.structuredOutput = structuredOutput
		self.resume = resume
		self.interrupt = interrupt
		self.permissionModeRoundTrip = permissionModeRoundTrip
	}
}

// MARK: - Family and identity

/// The CLI versions a family record describes, inclusive at both ends.
///
/// The range is descriptive. ``ClaudeAdmissionCoordinator`` does not consult it, so a version
/// inside the range is not a reason to expect admission.
public struct ClaudeCliVersionRange: Hashable, Sendable {
	/// The lowest version in the range.
	public let min: ClaudeCliVersion
	/// The highest version in the range.
	public let max: ClaudeCliVersion

	/// Creates a range without checking that `min` is at most `max`. Only the decoder checks.
	public init(min: ClaudeCliVersion, max: ClaudeCliVersion) {
		self.min = min
		self.max = max
	}
}

/// One certified pairing of a CLI binary with a way of launching it.
///
/// Certification covers the pair. The same binary under another launch profile, or another
/// binary under the same profile, is not certified by this record.
public struct ClaudeCertifiedIdentity: Hashable, Sendable {
	/// The digest of the certified executable's bytes.
	public let sha256: ClaudeSHA256
	/// The launch profile the binary was certified under.
	public let launchProfileKey: ClaudeLaunchProfileKey
	/// The signing class recorded at certification.
	///
	/// ``ClaudeAdmissionCoordinator`` does not compare it with the runtime's signing class. A
	/// host that needs that check must make it.
	public let signingClass: ClaudeExecutableSigningClass

	public init(sha256: ClaudeSHA256, launchProfileKey: ClaudeLaunchProfileKey,
				signingClass: ClaudeExecutableSigningClass) {
		self.sha256 = sha256
		self.launchProfileKey = launchProfileKey
		self.signingClass = signingClass
	}
}

/// A group of certified runtimes that behave alike and share one rating.
public struct ClaudeManifestFamily: Hashable, Sendable {
	/// The behavior the family was certified for. It is recorded offline and used only to
	/// match known-bad rules; a host cannot compute it before a turn.
	public let behaviorKey: ClaudeBehaviorKey
	/// The versions the record describes. Not used for admission.
	public let cliVersionRange: ClaudeCliVersionRange
	/// The exact identities that bind a runtime to this family.
	public let certifiedIdentities: [ClaudeCertifiedIdentity]
	/// The rating applied to every bound runtime.
	public let classification: ClaudeFamilyClassification
	/// What was certified for the family.
	public let capabilities: ClaudeFamilyCapabilities
	/// User-facing limitation text. The decoder requires at least one entry for a
	/// ``ClaudeFamilyClassification/limited`` family. Otherwise it may be empty.
	public let limitations: [String]
	/// Free-form evidence references. They do not affect admission.
	public let evidence: [String]

	public init(behaviorKey: ClaudeBehaviorKey, cliVersionRange: ClaudeCliVersionRange,
				certifiedIdentities: [ClaudeCertifiedIdentity],
				classification: ClaudeFamilyClassification,
				capabilities: ClaudeFamilyCapabilities,
				limitations: [String], evidence: [String]) {
		self.behaviorKey = behaviorKey
		self.cliVersionRange = cliVersionRange
		self.certifiedIdentities = certifiedIdentities
		self.classification = classification
		self.capabilities = capabilities
		self.limitations = limitations
		self.evidence = evidence
	}
}

/// What a known-bad rule matches. A rule always has exactly one criterion.
///
/// To block a binary however it is launched, use ``sha256(_:)``. The other two criteria apply
/// only to a runtime that is already bound to a single family.
public enum ClaudeKnownBadMatch: Hashable, Sendable {
	/// Matches a binary under every launch profile, certified or not.
	case sha256(ClaudeSHA256)
	/// Matches every runtime bound to the family with this behavior key.
	case behaviorKey(ClaudeBehaviorKey)
	/// Matches one binary, behavior and launch-profile combination.
	case certificationKey(ClaudeCertificationKey)
}

/// A manifest rule that blocks a runtime, even one that is otherwise certified.
public struct ClaudeKnownBadRule: Hashable, Sendable {
	/// What the rule matches.
	public let match: ClaudeKnownBadMatch
	/// Why the runtime is blocked. Returned with the classification and the rejection.
	public let reason: String

	public init(match: ClaudeKnownBadMatch, reason: String) {
		self.match = match
		self.reason = reason
	}
}

/// The certified runtimes and known-bad rules that admission is decided against.
///
/// The host loads the bytes and passes them to ``decode(from:)``. The package bundles no
/// manifest and never fetches one.
public struct ClaudeCompatibilityManifest: Hashable, Sendable {
	/// The manifest format version. The decoder accepts only `1`.
	public let schemaVersion: Int
	/// The manifest's revision, written as a date and ordinal such as `2026-07-21.1`.
	public let manifestVersion: String
	/// The certified families. Order does not affect admission.
	public let families: [ClaudeManifestFamily]
	/// Blocking rules, checked in order before any admission.
	public let knownBadRules: [ClaudeKnownBadRule]

	/// Creates a manifest without the checks ``decode(from:)`` makes. Suited to tests and
	/// in-process fixtures.
	public init(schemaVersion: Int, manifestVersion: String,
				families: [ClaudeManifestFamily], knownBadRules: [ClaudeKnownBadRule]) {
		self.schemaVersion = schemaVersion
		self.manifestVersion = manifestVersion
		self.families = families
		self.knownBadRules = knownBadRules
	}

	/// A fallback for hosts that have no usable manifest: no families and no known-bad rules.
	///
	/// This does not disable enforcement. No identity can match, so every enforcing stage
	/// rejects every resolved runtime as ``ClaudeAdmissionRejectReason/behaviorUnavailable``.
	/// ``ClaudeAdmissionEnforcementStage/observeOnly`` still admits. The decoder never returns
	/// this value; the host chooses it.
	public static let empty = ClaudeCompatibilityManifest(
		schemaVersion: 1, manifestVersion: "", families: [], knownBadRules: [])
}

// MARK: - Decoding errors

/// Why a manifest was rejected.
///
/// One problem is reported even if there are several. Some cases carry text from the
/// manifest, so treat that text as untrusted when logging it.
public enum ClaudeManifestDecodingError: Error, Equatable {
	/// The bytes were not valid JSON, or the top level was not an object.
	case notAnObject
	/// A required property was absent. The value is its name.
	case missingKey(String)
	/// A property had the wrong JSON type. Integers written as `1.0` are included.
	case wrongType(field: String)
	/// An object carried a property outside its schema allow-list
	/// (`additionalProperties: false`).
	case unexpectedProperty(object: String, property: String)
	/// `schemaVersion` was not `1`.
	case unexpectedSchemaVersion(Int)
	/// `manifestVersion` was not a date and ordinal such as `2026-07-21.1`.
	case malformedManifestVersion(String)
	/// A digest was not 64 lowercase hexadecimal characters.
	case invalidHash(field: String)
	/// A string was outside the property's fixed vocabulary.
	case invalidEnum(field: String, value: String)
	/// A CLI version was not a plain `major.minor.patch`. Prerelease suffixes are rejected.
	case malformedVersion(String)
	/// A version range had `min` greater than `max`.
	case invertedVersionRange
	/// An array that must have content was empty (`families`, `certifiedIdentities`, or the
	/// `limitations` of a limited family).
	case emptyArray(field: String)
	/// A string that must have content was empty (`limitations` and `evidence` items,
	/// interrupt `evidence`, a known-bad `reason`).
	case emptyString(field: String)
	/// `abortSignals` did not carry exactly two distinct signals.
	case invalidAbortSignalCardinality(Int)
	/// A known-bad `match` object carried a number of recognised axes other than
	/// exactly one.
	case knownBadMatchAxisCount(Int)
	/// The same `(sha256, launchProfileKey)` appeared in more than one certified
	/// identity across the manifest. Exact-identity binding requires this pair to be
	/// globally unique, or admission would depend on family order.
	case duplicateCertifiedIdentity
}

// MARK: - Fail-closed decoder

public extension ClaudeCompatibilityManifest {
	/// Decodes a version 1 manifest, rejecting anything malformed.
	///
	/// Decoding is all or nothing. Unknown properties, unknown vocabulary, bad digests or
	/// versions, an empty `families` array and duplicate certified identities all throw.
	/// Nothing is skipped, repaired or defaulted, and there is no partial result.
	///
	/// On failure, stay conservative: use ``empty`` or a previously decoded manifest. Do not
	/// treat the error as permission to skip admission. Decoding does not authenticate the
	/// bytes, so the host must trust their source.
	///
	/// - Parameter data: The manifest's JSON.
	/// - Returns: The decoded manifest.
	/// - Throws: ``ClaudeManifestDecodingError``.
	static func decode(from data: Data) throws -> ClaudeCompatibilityManifest {
		let parsed: Any
		do {
			parsed = try JSONSerialization.jsonObject(with: data, options: [])
		} catch {
			throw ClaudeManifestDecodingError.notAnObject
		}
		guard let root = parsed as? [String: Any] else {
			throw ClaudeManifestDecodingError.notAnObject
		}
		try Decode.requireOnlyKeys(root, allowed: ["schemaVersion", "manifestVersion",
			"families", "knownBadRules"], object: "manifest")

		let schemaVersion = try Decode.int(root, "schemaVersion")
		guard schemaVersion == 1 else {
			throw ClaudeManifestDecodingError.unexpectedSchemaVersion(schemaVersion)
		}
		let manifestVersion = try Decode.string(root, "manifestVersion")
		guard Decode.isDateOrdinal(manifestVersion) else {
			throw ClaudeManifestDecodingError.malformedManifestVersion(manifestVersion)
		}

		let familyValues = try Decode.array(root, "families")
		guard !familyValues.isEmpty else {
			throw ClaudeManifestDecodingError.emptyArray(field: "families")
		}
		let families = try familyValues.map(decodeFamily)
		try requireUniqueCertifiedIdentities(families)
		let knownBadRules = try Decode.array(root, "knownBadRules").map(decodeKnownBadRule)

		return ClaudeCompatibilityManifest(
			schemaVersion: schemaVersion,
			manifestVersion: manifestVersion,
			families: families,
			knownBadRules: knownBadRules)
	}

	private static func decodeFamily(_ raw: Any) throws -> ClaudeManifestFamily {
		let object = try Decode.asObject(raw, field: "families[]")
		try Decode.requireOnlyKeys(object, allowed: ["behaviorKey", "cliVersionRange",
			"certifiedIdentities", "classification", "capabilities", "limitations",
			"evidence"], object: "family")

		let behaviorKey = ClaudeBehaviorKey(digest: try Decode.hash(object, "behaviorKey"))
		let range = try decodeVersionRange(Decode.object(object, "cliVersionRange"))

		let identityValues = try Decode.array(object, "certifiedIdentities")
		guard !identityValues.isEmpty else {
			throw ClaudeManifestDecodingError.emptyArray(field: "certifiedIdentities")
		}
		let identities = try identityValues.map(decodeIdentity)

		let classification: ClaudeFamilyClassification = try Decode.enumValue(object, "classification")
		let capabilities = try decodeCapabilities(Decode.object(object, "capabilities"))
		let limitations = try Decode.nonEmptyStringArray(object, "limitations")
		// A limited admission must always give the user a reason.
		guard classification != .limited || !limitations.isEmpty else {
			throw ClaudeManifestDecodingError.emptyArray(field: "limitations")
		}
		let evidence = try Decode.nonEmptyStringArray(object, "evidence")

		return ClaudeManifestFamily(
			behaviorKey: behaviorKey, cliVersionRange: range,
			certifiedIdentities: identities, classification: classification,
			capabilities: capabilities, limitations: limitations, evidence: evidence)
	}

	private static func decodeVersionRange(_ object: [String: Any]) throws -> ClaudeCliVersionRange {
		try Decode.requireOnlyKeys(object, allowed: ["min", "max"], object: "cliVersionRange")
		let min = try decodeExactVersion(object, "min")
		let max = try decodeExactVersion(object, "max")
		guard min <= max else { throw ClaudeManifestDecodingError.invertedVersionRange }
		return ClaudeCliVersionRange(min: min, max: max)
	}

	/// The schema's `exactVersion` is a bare `major.minor.patch` triple — a
	/// prerelease suffix is invalid even though `ClaudeCliVersion.parse` would accept
	/// one. Validate the raw string against the triple shape BEFORE parsing.
	private static func decodeExactVersion(_ object: [String: Any], _ key: String) throws -> ClaudeCliVersion {
		let raw = try Decode.string(object, key)
		guard Decode.isBareTriple(raw), let version = ClaudeCliVersion.parse(raw) else {
			throw ClaudeManifestDecodingError.malformedVersion(raw)
		}
		return version
	}

	private static func decodeIdentity(_ raw: Any) throws -> ClaudeCertifiedIdentity {
		let object = try Decode.asObject(raw, field: "certifiedIdentities[]")
		try Decode.requireOnlyKeys(object, allowed: ["sha256", "launchProfileKey",
			"signingClass"], object: "certifiedIdentity")
		return ClaudeCertifiedIdentity(
			sha256: try Decode.hash(object, "sha256"),
			launchProfileKey: ClaudeLaunchProfileKey(digest: try Decode.hash(object, "launchProfileKey")),
			signingClass: try Decode.enumValue(object, "signingClass"))
	}

	/// Exact-identity binding requires `(sha256, launchProfileKey)` to be globally
	/// unique; otherwise the coordinator's family match would depend on family order.
	/// A packaged manifest violating this fails to decode (→ conservative fallback).
	private static func requireUniqueCertifiedIdentities(_ families: [ClaudeManifestFamily]) throws {
		var seen: Set<String> = []
		for family in families {
			for identity in family.certifiedIdentities {
				let key = identity.sha256.value + "|" + identity.launchProfileKey.digest.value
				guard seen.insert(key).inserted else {
					throw ClaudeManifestDecodingError.duplicateCertifiedIdentity
				}
			}
		}
	}

	private static func decodeCapabilities(_ object: [String: Any]) throws -> ClaudeFamilyCapabilities {
		try Decode.requireOnlyKeys(object, allowed: ["models", "effortLevels",
			"structuredOutput", "resume", "interrupt", "permissionModeRoundTrip"],
			object: "capabilities")
		return ClaudeFamilyCapabilities(
			models: try Decode.stringArray(object, "models"),
			effortLevels: try Decode.stringArray(object, "effortLevels"),
			structuredOutput: try decodeCapabilityEvidence(Decode.object(object, "structuredOutput")),
			resume: try decodeCapabilityEvidence(Decode.object(object, "resume")),
			interrupt: try decodeInterrupt(Decode.object(object, "interrupt")),
			permissionModeRoundTrip: try Decode.bool(object, "permissionModeRoundTrip"))
	}

	private static func decodeCapabilityEvidence(_ object: [String: Any]) throws -> ClaudeCapabilityEvidence {
		try Decode.requireOnlyKeys(object, allowed: ["state", "evidence"], object: "certifiedCapability")
		// The schema puts no minLength on a certifiedCapability's evidence, so an
		// empty string is valid here (unlike interrupt evidence below).
		return ClaudeCapabilityEvidence(
			state: try Decode.enumValue(object, "state"),
			evidence: try Decode.string(object, "evidence"))
	}

	private static func decodeInterrupt(_ object: [String: Any]) throws -> ClaudeInterruptCapability {
		try Decode.requireOnlyKeys(object, allowed: ["state", "method", "abortSignals",
			"evidence"], object: "interruptCapability")
		let signalStrings = try Decode.stringArray(object, "abortSignals")
		var signals: Set<ClaudeAbortSignal> = []
		for raw in signalStrings {
			guard let signal = ClaudeAbortSignal(rawValue: raw) else {
				throw ClaudeManifestDecodingError.invalidEnum(field: "abortSignals", value: raw)
			}
			signals.insert(signal)
		}
		// uniqueItems + minItems 2 + maxItems 2. The RAW array length must be 2 as
		// well as the deduplicated set, or a 3-element array carrying a duplicate of a
		// valid signal would slip past a set-count-only check (maxItems violation).
		// Report the raw length when the array size is wrong, and the distinct count
		// when the array is length 2 but not unique.
		guard signalStrings.count == 2, signals.count == 2 else {
			let reported = signalStrings.count == 2 ? signals.count : signalStrings.count
			throw ClaudeManifestDecodingError.invalidAbortSignalCardinality(reported)
		}
		let evidence = try Decode.string(object, "evidence")
		guard !evidence.isEmpty else {
			throw ClaudeManifestDecodingError.emptyString(field: "evidence")
		}
		return ClaudeInterruptCapability(
			state: try Decode.enumValue(object, "state"),
			method: try Decode.enumValue(object, "method"),
			abortSignals: signals,
			evidence: evidence)
	}

	private static func decodeKnownBadRule(_ raw: Any) throws -> ClaudeKnownBadRule {
		let object = try Decode.asObject(raw, field: "knownBadRules[]")
		try Decode.requireOnlyKeys(object, allowed: ["match", "reason"], object: "knownBadRule")
		let match = try Decode.object(object, "match")
		try Decode.requireOnlyKeys(match, allowed: ["sha256", "behaviorKey",
			"certificationKey"], object: "knownBadRule.match")
		var axes: [ClaudeKnownBadMatch] = []
		if match["sha256"] != nil {
			axes.append(.sha256(try Decode.hash(match, "sha256")))
		}
		if match["behaviorKey"] != nil {
			axes.append(.behaviorKey(ClaudeBehaviorKey(digest: try Decode.hash(match, "behaviorKey"))))
		}
		if match["certificationKey"] != nil {
			axes.append(.certificationKey(ClaudeCertificationKey(digest: try Decode.hash(match, "certificationKey"))))
		}
		guard axes.count == 1 else {
			throw ClaudeManifestDecodingError.knownBadMatchAxisCount(axes.count)
		}
		let reason = try Decode.string(object, "reason")
		guard !reason.isEmpty else { throw ClaudeManifestDecodingError.emptyString(field: "reason") }
		return ClaudeKnownBadRule(match: axes[0], reason: reason)
	}
}

// MARK: - Typed accessors with specific failures

private enum Decode {
	/// Reject any property outside the schema allow-list (`additionalProperties:
	/// false`). Named so the failure points at the offending object AND key.
	static func requireOnlyKeys(_ dict: [String: Any], allowed: Set<String>,
								object: String) throws {
		for key in dict.keys where !allowed.contains(key) {
			throw ClaudeManifestDecodingError.unexpectedProperty(object: object, property: key)
		}
	}

	static func asObject(_ raw: Any, field: String) throws -> [String: Any] {
		guard let object = raw as? [String: Any] else {
			throw ClaudeManifestDecodingError.wrongType(field: field)
		}
		return object
	}

	static func object(_ dict: [String: Any], _ key: String) throws -> [String: Any] {
		guard let value = dict[key] else { throw ClaudeManifestDecodingError.missingKey(key) }
		guard let object = value as? [String: Any] else {
			throw ClaudeManifestDecodingError.wrongType(field: key)
		}
		return object
	}

	static func array(_ dict: [String: Any], _ key: String) throws -> [Any] {
		guard let value = dict[key] else { throw ClaudeManifestDecodingError.missingKey(key) }
		guard let array = value as? [Any] else {
			throw ClaudeManifestDecodingError.wrongType(field: key)
		}
		return array
	}

	static func stringArray(_ dict: [String: Any], _ key: String) throws -> [String] {
		try array(dict, key).map { element in
			guard let string = element as? String else {
				throw ClaudeManifestDecodingError.wrongType(field: key)
			}
			return string
		}
	}

	/// A string array whose items each carry `minLength: 1` (schema `limitations`,
	/// `evidence`). The array itself may be empty; an empty ITEM is rejected.
	static func nonEmptyStringArray(_ dict: [String: Any], _ key: String) throws -> [String] {
		let values = try stringArray(dict, key)
		for value in values where value.isEmpty {
			throw ClaudeManifestDecodingError.emptyString(field: key)
		}
		return values
	}

	static func string(_ dict: [String: Any], _ key: String) throws -> String {
		guard let value = dict[key] else { throw ClaudeManifestDecodingError.missingKey(key) }
		guard let string = value as? String else {
			throw ClaudeManifestDecodingError.wrongType(field: key)
		}
		return string
	}

	static func bool(_ dict: [String: Any], _ key: String) throws -> Bool {
		guard let value = dict[key] else { throw ClaudeManifestDecodingError.missingKey(key) }
		// JSONSerialization surfaces booleans as NSNumber; guard against a numeric
		// masquerading as a bool by requiring the CFBoolean type.
		guard let number = value as? NSNumber,
			  CFGetTypeID(number) == CFBooleanGetTypeID() else {
			throw ClaudeManifestDecodingError.wrongType(field: key)
		}
		return number.boolValue
	}

	/// A strict integer, aligned to the AUTHORITATIVE build-time validator. The
	/// committed complete-inline Python validator types `integer` as
	/// `isinstance(v, int) and not isinstance(v, bool)`, and Python decodes `1.0` as a
	/// `float`, so the build gate REJECTS `1.0`. To keep the two gates in parity, this
	/// decoder rejects any float-typed number too — `1.0`, `1.5`, and `1e309` all
	/// fail; only an integer-typed JSON number is accepted. (`NSNumber.intValue` would
	/// otherwise silently truncate `1.5 → 1` and pass a subsequent `== 1` check.)
	static func int(_ dict: [String: Any], _ key: String) throws -> Int {
		guard let value = dict[key] else { throw ClaudeManifestDecodingError.missingKey(key) }
		guard let number = value as? NSNumber,
			  CFGetTypeID(number) != CFBooleanGetTypeID(),
			  !CFNumberIsFloatType(number) else {
			throw ClaudeManifestDecodingError.wrongType(field: key)
		}
		return number.intValue
	}

	static func hash(_ dict: [String: Any], _ key: String) throws -> ClaudeSHA256 {
		let raw = try string(dict, key)
		guard let sha = ClaudeSHA256(raw) else {
			throw ClaudeManifestDecodingError.invalidHash(field: key)
		}
		return sha
	}

	static func enumValue<T: RawRepresentable>(_ dict: [String: Any], _ key: String) throws -> T
	where T.RawValue == String {
		let raw = try string(dict, key)
		guard let value = T(rawValue: raw) else {
			throw ClaudeManifestDecodingError.invalidEnum(field: key, value: raw)
		}
		return value
	}

	// MARK: Pattern validators (structural, not regex — keeps the core dependency-free)

	/// `^[0-9]{4}-[0-9]{2}-[0-9]{2}\.[0-9]+$` — a date ordinal, never a timestamp.
	static func isDateOrdinal(_ s: String) -> Bool {
		let halves = s.split(separator: ".", omittingEmptySubsequences: false)
		guard halves.count == 2, isAllDigits(halves[1]) else { return false }
		let date = halves[0].split(separator: "-", omittingEmptySubsequences: false)
		guard date.count == 3 else { return false }
		let lengths = [4, 2, 2]
		for (part, length) in zip(date, lengths) where part.count != length || !isAllDigits(part) {
			return false
		}
		return true
	}

	/// `^[0-9]+\.[0-9]+\.[0-9]+$` — a bare version triple, no prerelease.
	static func isBareTriple(_ s: String) -> Bool {
		let parts = s.split(separator: ".", omittingEmptySubsequences: false)
		return parts.count == 3 && parts.allSatisfy(isAllDigits)
	}

	private static func isAllDigits(_ s: Substring) -> Bool {
		!s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber }
	}
}
