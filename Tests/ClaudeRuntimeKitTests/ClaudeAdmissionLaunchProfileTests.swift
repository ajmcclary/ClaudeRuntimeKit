import XCTest
import ClaudeRuntimeKit

/// One certified binary, launched with a certified and an uncertified launch profile.
///
/// The other admission suites vary the binary digest. These tests hold the binary, and so the
/// CLI version, fixed and vary only the launch profile. The import is deliberately not
/// `@testable`: these are the calls the README's admission example makes. Everything is
/// synthetic and no CLI runs.
final class ClaudeAdmissionLaunchProfileTests: XCTestCase {

	private let enforcingStages: [ClaudeAdmissionEnforcementStage] =
		[.enforceKnownBad, .enforceLimited, .enforceAll]

	private let binary = ClaudeSHA256(String(repeating: "b", count: 64))!
	private let behaviorKey = ClaudeBehaviorKey(
		digest: ClaudeSHA256(String(repeating: "a", count: 64))!)

	private var runtime: ClaudeRuntimeIdentity {
		ClaudeRuntimeIdentity(
			resolvedPath: "/example/claude", realPath: "/example/claude", sha256: binary,
			sizeBytes: 1, signingClass: .appleDeveloperID, pathClass: .userLocal)!
	}

	/// The certified profile is `resume: false`. Only `resumeRequested` differs otherwise.
	private func profileKey(resume: Bool) -> ClaudeLaunchProfileKey {
		ClaudeLaunchProfileKey(input: ClaudeLaunchProfileKeyInput(
			commandNameClass: .explicitPath, resumeRequested: resume,
			modelRoute: .defaultRoute, effortClass: .defaultEffort,
			permissionModeClass: .requireApproval, backendClass: .standardClaude,
			authenticationModeClass: .anthropicAPIKey, workingDirectoryClass: .workspaceRoot,
			mcpConfigPresent: false, mcpStrictMode: false,
			disallowedToolsDigest: ClaudeDisallowedToolsDigest(toolNames: [])))
	}

	private func coordinator(knownBad: [ClaudeKnownBadRule] = []) -> ClaudeAdmissionCoordinator {
		let version = ClaudeCliVersion(major: 2, minor: 1, patch: 216)!
		let uncertified = ClaudeCapabilityEvidence(state: .uncertified, evidence: "")
		let family = ClaudeManifestFamily(
			behaviorKey: behaviorKey,
			cliVersionRange: ClaudeCliVersionRange(min: version, max: version),
			certifiedIdentities: [ClaudeCertifiedIdentity(
				sha256: binary, launchProfileKey: profileKey(resume: false),
				signingClass: .appleDeveloperID)],
			classification: .supported,
			capabilities: ClaudeFamilyCapabilities(
				models: [], effortLevels: [], structuredOutput: uncertified, resume: uncertified,
				interrupt: ClaudeInterruptCapability(
					state: .certified, method: .inFlightCanary,
					abortSignals: [.assistantAborted, .resultTerminalReasonAbortedStreaming],
					evidence: "example"),
				permissionModeRoundTrip: true),
			limitations: [], evidence: ["example"])
		return ClaudeAdmissionCoordinator(manifest: ClaudeCompatibilityManifest(
			schemaVersion: 1, manifestVersion: "2026-01-01.1",
			families: [family], knownBadRules: knownBad))
	}

	/// Both phases, with validation passed so that only the launch profile can reject.
	private func evaluations(_ coordinator: ClaudeAdmissionCoordinator, resume: Bool,
							 stage: ClaudeAdmissionEnforcementStage) -> [ClaudeAdmissionEvaluation] {
		let key = profileKey(resume: resume)
		let validation = ClaudeBehavioralValidator.validate(
			initializeResponseWellFormed: true, permissionModeRoundTripSucceeded: true)
		return [
			coordinator.evaluatePrelaunch(
				.resolved(identity: runtime, launchProfileKey: key), stage: stage),
			coordinator.evaluatePostInitialize(
				.resolved(identity: runtime, launchProfileKey: key, validation: validation),
				stage: stage),
		]
	}

	func testMatchedProfileIsCertifiedAndAdmittedAtEveryStage() {
		let offered = ClaudeOfferedCapabilities(
			models: [], effortLevels: [], structuredOutput: false,
			resume: false, permissionModeRoundTrip: true)
		let expected: [(ClaudeAdmissionEnforcementStage, ClaudeAdmissionDecision)] = [
			(.observeOnly, .admitUnrestricted),
			(.enforceKnownBad, .admitUnrestricted),
			(.enforceLimited, .admitFull(offered)),
			(.enforceAll, .admitFull(offered)),
		]
		for (stage, decision) in expected {
			for result in evaluations(coordinator(), resume: false, stage: stage) {
				XCTAssertEqual(result.decision, decision, "\(stage)")
				XCTAssertEqual(result.assessment.classification, .fullyCertified, "\(stage)")
				XCTAssertEqual(result.assessment.interrupt, .certified, "\(stage)")
				XCTAssertEqual(result.assessment.offered, offered, "\(stage)")
			}
		}
	}

	func testMismatchedProfileOnCertifiedBinaryIsUnavailable() {
		XCTAssertNotEqual(profileKey(resume: false), profileKey(resume: true))
		for stage in ClaudeAdmissionEnforcementStage.allCases {
			for result in evaluations(coordinator(), resume: true, stage: stage) {
				XCTAssertEqual(
					result.decision,
					stage == .observeOnly ? .admitUnrestricted : .reject(.behaviorUnavailable),
					"\(stage)")
				// The finding is the same at every stage and borrows nothing from the family
				// that certifies this binary under the other profile.
				XCTAssertEqual(result.assessment, ClaudeAdmissionAssessment(
					classification: .behaviorUnavailable, interrupt: .uncertified,
					offered: .none, limitations: []), "\(stage)")
			}
		}
	}

	/// A digest rule covers the binary however it is launched, so an uncertified profile must
	/// not hide the known-bad reason behind `behaviorUnavailable`.
	func testDigestRuleReportsKnownBadUnderEitherProfile() {
		let subject = coordinator(knownBad: [
			ClaudeKnownBadRule(match: .sha256(binary), reason: "example: blocked binary"),
		])
		for resume in [false, true] {
			for stage in enforcingStages {
				for result in evaluations(subject, resume: resume, stage: stage) {
					XCTAssertEqual(result.decision, .reject(.knownBad("example: blocked binary")))
					XCTAssertEqual(result.assessment.limitations, ["example: blocked binary"])
				}
			}
		}
	}

	/// A certification rule covers one combination. It blocks the certified profile, while the
	/// other profile is still rejected, but for being uncertified.
	func testCertificationRuleIsScopedToItsLaunchProfile() {
		let certification = ClaudeCertificationKey(input: ClaudeCertificationKeyInput(
			binarySHA256: binary, behaviorKey: behaviorKey,
			launchProfileKey: profileKey(resume: false)))
		let subject = coordinator(knownBad: [
			ClaudeKnownBadRule(match: .certificationKey(certification), reason: "example: revoked"),
		])
		for stage in enforcingStages {
			for result in evaluations(subject, resume: false, stage: stage) {
				XCTAssertEqual(result.decision, .reject(.knownBad("example: revoked")))
			}
			for result in evaluations(subject, resume: true, stage: stage) {
				XCTAssertEqual(result.decision, .reject(.behaviorUnavailable))
			}
		}
	}

	/// Exercises the README example's calls and pins the lines it says are printed.
	func testReadmeExampleReportsTheDocumentedResults() {
		let subject = coordinator()
		func report(resume: Bool, stage: ClaudeAdmissionEnforcementStage) -> String {
			let result = subject.evaluatePrelaunch(
				.resolved(identity: runtime, launchProfileKey: profileKey(resume: resume)),
				stage: stage)
			let finding = result.assessment.classification.durableCacheToken
			switch result.decision {
			case .admitUnrestricted: return "\(finding): start as requested"
			case .admitFull(let offered): return "\(finding): start, resume offered: \(offered.resume)"
			case .admitLimited(_, _, let limitations): return "\(finding): start, show \(limitations)"
			case .reject(.behaviorUnavailable): return "\(finding): do not start, not certified"
			case .reject(let reason): return "\(finding): do not start, \(reason)"
			}
		}
		XCTAssertEqual(report(resume: false, stage: .observeOnly), "exactCertified: start as requested")
		XCTAssertEqual(report(resume: true, stage: .observeOnly), "noExactMatch: start as requested")
		XCTAssertEqual(report(resume: false, stage: .enforceAll),
					   "exactCertified: start, resume offered: false")
		XCTAssertEqual(report(resume: true, stage: .enforceAll),
					   "noExactMatch: do not start, not certified")
	}
}
