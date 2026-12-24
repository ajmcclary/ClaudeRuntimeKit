# ClaudeRuntimeKit

Deterministic runtime foundations for hosts that drive the Claude Code CLI.

ClaudeRuntimeKit holds the parts of a Claude Code integration that are pure values and
policy: parsing the CLI version, identifying a runtime and deciding whether to admit it,
decoding the `stream-json` output line by line without losing evidence, assembling
streamed tool input, reconciling turn lifecycle, accounting for token usage, and
redacting credentials from diagnostics. It performs no filesystem or process I/O. Your
host runs `claude`, reads its output and stores state. This package interprets what the
host hands it and returns values that the host acts on.

## What's inside

- `ClaudeCliVersion` — strict SemVer parsing of `claude --version` output (including
  the `(Claude Code)` suffix); malformed input is `nil`, never a guessed version.
- `ClaudeRuntimeIdentity`, `ClaudeSHA256`, `ClaudeRuntimeResolution` — a resolved
  runtime (binary digest, bounded signing/path classes) or a typed unresolvable reason.
- `ClaudeBehaviorKey`, `ClaudeLaunchProfileKey`, `ClaudeCertificationKey` — typed
  compatibility keys, each a SHA-256 over a domain-separated canonical encoding of its
  `…KeyInput`.
- `ClaudeCompatibilityManifest` — the certified-runtime manifest. `decode(from:)` takes
  `Data` and fails closed on any shape outside the schema (`ClaudeManifestDecodingError`);
  the manifest file itself is supplied by the host.
- `ClaudeAdmissionCoordinator`, `ClaudeAdmissionEnforcementStage`,
  `ClaudeAdmissionEnforcementResolution`, `ClaudeBehavioralValidator` — pre-launch and
  post-initialize admission decisions, staged enforcement with fail-safe override
  precedence, and validation of the `initialize` response.
- `ClaudeEventEnvelope` — lossless per-line decode of the NDJSON stream. It keeps the
  original line bytes, so unknown fields and exact integers survive, and it exposes
  routing fields (`type`, `subtype`, `sessionID`, `messageID`, …).
- `ClaudeRuntimeEvent`, `ClaudeJSONValue` — the normalized event vocabulary (system
  init, assistant text, tool use/result/progress, result, usage, stream, status,
  failure, …). Fields the vocabulary does not model are kept as closed JSON values.
- `ClaudePartialToolInputAssembler` — joins streamed `input_json_delta` fragments per
  message and block, then parses each block once at block stop.
- `ClaudeAbortArtifactFilter` — recognizes CLI error text that is an artifact of an aborted
  or interrupted turn (truncated-stream parse noise, `AbortError`, non-fatal lock contention,
  internal diagnostics) so a host can keep it out of the transcript.
- `ClaudeCredentialRedactor`, `ClaudeRuntimeDiagnostic`,
  `ClaudeRuntimeDiagnosticAccumulator` — key-based structural redaction and bounded,
  fingerprinted diagnostics for lines the normalized lane could not consume.
- `ClaudeLifecycleIngressStamper`, `ClaudeLifecycleNormalizer`,
  `ClaudeLifecycleReconciler`, `ClaudeLifecycleParity`, `ClaudeLifecycleDriftRecorder` —
  stamp lifecycle inputs with transport epoch and turn generation, then reconcile them
  into explicit completion decisions that the host applies.
- `ClaudeUsageLedger`, `ClaudeUsageBreakdown`, `ClaudeUsageIdentity` — replay-safe,
  cache-aware token accounting that keeps subagent usage out of the parent turn's total.

## When to use it

- You launch the Claude Code CLI yourself and need deterministic, testable rules for
  versioning, admission, stream decoding, lifecycle, and usage.
- You want those rules without pulling in process, storage, or UI code. The package
  depends only on Foundation and CryptoKit.

## When not to use it

- **For an end-to-end Claude client** (process launch, connection, control protocol,
  sessions, permissions), use [AgentExecutionKit](https://github.com/ajmcclary/AgentExecutionKit)'s
  `AgentClaude*` products. They build on this package. The stateful translator that turns
  envelopes into `ClaudeRuntimeEvent`s lives there, in `AgentClaudeProtocol`.
- **For provider-neutral agent vocabulary**, use
  [AgentRuntimeKit](https://github.com/ajmcclary/AgentRuntimeKit). This package is
  Claude-specific and does not abstract over providers.
- **For other providers:** use [CodexRuntimeKit](https://github.com/ajmcclary/CodexRuntimeKit)
  for Codex and [OpenCodeRuntimeKit](https://github.com/ajmcclary/OpenCodeRuntimeKit) for
  OpenCode.
- **Out of scope:** process spawning and termination, executable discovery, environment
  composition, launch-profile *construction*, authentication and credential storage,
  loading or generating the compatibility manifest, persistence, session and transcript
  ownership, permission policy, and UI.

## Installation

```swift
dependencies: [
    // 0.1.0-beta.5 is a prerelease identifier — SwiftPM only resolves
    // prerelease tags when the lower bound itself names one.
    .package(url: "https://github.com/ajmcclary/ClaudeRuntimeKit.git", .upToNextMinor(from: "0.1.0-beta.5"))
]
```

```swift
.target(
    name: "MyTarget",
    dependencies: [.product(name: "ClaudeRuntimeKit", package: "ClaudeRuntimeKit")]
)
```

## Usage

```swift
import ClaudeRuntimeKit
import Foundation

// Version gate: the host runs `claude --version`; the kit only parses the output.
let version = ClaudeCliVersion.parse("2.1.216 (Claude Code)")!
let minimum = ClaudeCliVersion(major: 2, minor: 1, patch: 200)!
print(version, version >= minimum)                    // 2.1.216 true

// Lossless per-line decode of the stream-json output. Raw bytes are always kept.
let line = Data(#"{"type":"system","subtype":"init","session_id":"s1"}"#.utf8)
let envelope = ClaudeEventEnvelope.decode(line: line)
print(envelope.type ?? "-", envelope.sessionID ?? "-") // system s1

// Streamed `input_json_delta` fragments are concatenated and parsed once, at block stop.
var assembler = ClaudePartialToolInputAssembler()
assembler.beginBlock(messageID: "m1", blockIndex: 0, toolUseID: "toolu_1", toolName: "Bash")
_ = assembler.appendPartialJSON(messageID: "m1", blockIndex: 0, fragment: #"{"command":"#)
_ = assembler.appendPartialJSON(messageID: "m1", blockIndex: 0, fragment: #""ls"}"#)
if case .assembled(let call) = assembler.finishBlock(messageID: "m1", blockIndex: 0) {
    print(call.toolName ?? "-", call.input["command"] ?? "-") // Bash ls
}

// Replay-safe usage accounting: a second delivery of the same fact is a no-op.
var ledger = ClaudeUsageLedger()
let usage = ClaudeUsageBreakdown(inputTokens: 1_200, outputTokens: 300,
                                 cacheCreationInputTokens: 0, cacheReadInputTokens: 800)
let fact = ClaudeUsageIdentity(sessionID: "s1", messageID: "m1", phase: .assistantSnapshot)
print(ledger.ingest(identity: fact, scope: .topLevel, breakdown: usage)) // applied
print(ledger.ingest(identity: fact, scope: .topLevel, breakdown: usage)) // duplicateIgnored
print(ledger.turnTotal.contextUsedTokens)             // 2000 (output tokens excluded)

// Structural, key-based redaction before anything reaches a log.
print(ClaudeCredentialRedactor.redact(["apiKey": "sk-live", "input_tokens": 12]))
// ["apiKey": "<redacted>", "input_tokens": 12]
```

### Deciding whether to admit a runtime

Admission answers one question before the first turn: may this host run this CLI
embedded? It compares two values with a manifest that the host supplies:

- the SHA-256 digest of the executable, from `ClaudeRuntimeIdentity`;
- the launch-profile key, from `ClaudeLaunchProfileKeyInput`, which describes how the
  host is about to launch it (permission mode, authentication, resume, MCP and so on).

Both must equal one certified identity. The CLI version is not an input, so the same
version, or even the same binary, launched with an uncertified profile is not certified.

Evaluate twice. `evaluatePrelaunch` runs before the process starts and is provisional.
`evaluatePostInitialize` runs after the CLI answers `initialize` and before the first user
message, and is final. Each returns an `assessment`, which classifies the runtime and is
the same at every stage, and a `decision`, which is what the host acts on.

| Stage | Certified runtime | Uncertified launch profile or binary |
| --- | --- | --- |
| `observeOnly` | `admitUnrestricted` | `admitUnrestricted` |
| `enforceKnownBad` | `admitUnrestricted` | `reject(.behaviorUnavailable)` |
| `enforceLimited` | `admitFull` or `admitLimited` | `reject(.behaviorUnavailable)` |
| `enforceAll` | as above, and failed validation rejects | `reject(.behaviorUnavailable)` |

"Certified" here means bound to a supported or limited family with certified interrupt
support. Every enforcing stage also rejects known-bad, external-only, ambiguous and
unidentifiable runtimes, and a final decision requested without a validation outcome.

The host carries out the decision:

| Decision | Before launch | After `initialize` |
| --- | --- | --- |
| `admitUnrestricted` | Start the process as requested. | Send the first message. |
| `admitFull` | Start it with only the offered capabilities. | Offer only those capabilities. |
| `admitLimited` | As `admitFull`, and show the limitations. | As `admitFull`, and show the limitations. |
| `reject` | Do not start the process. | Send no message and shut down the child. |

This example launches one synthetic binary with two profiles. It never runs a CLI.

```swift
import ClaudeRuntimeKit

// Synthetic values. A real host hashes the executable and decodes its manifest with
// `ClaudeCompatibilityManifest.decode(from:)`.
let binary = ClaudeSHA256(String(repeating: "b", count: 64))!
let runtime = ClaudeRuntimeIdentity(
    resolvedPath: "/example/claude", realPath: "/example/claude", sha256: binary,
    sizeBytes: 1, signingClass: .appleDeveloperID, pathClass: .userLocal)!

func profileKey(resume: Bool) -> ClaudeLaunchProfileKey {
    ClaudeLaunchProfileKey(input: ClaudeLaunchProfileKeyInput(
        commandNameClass: .explicitPath, resumeRequested: resume,
        modelRoute: .defaultRoute, effortClass: .defaultEffort,
        permissionModeClass: .requireApproval, backendClass: .standardClaude,
        authenticationModeClass: .anthropicAPIKey, workingDirectoryClass: .workspaceRoot,
        mcpConfigPresent: false, mcpStrictMode: false,
        disallowedToolsDigest: ClaudeDisallowedToolsDigest(toolNames: [])))
}

// The manifest certifies the binary for fresh sessions only.
let version = ClaudeCliVersion(major: 2, minor: 1, patch: 216)!
let uncertified = ClaudeCapabilityEvidence(state: .uncertified, evidence: "")
let family = ClaudeManifestFamily(
    behaviorKey: ClaudeBehaviorKey(digest: ClaudeSHA256(String(repeating: "a", count: 64))!),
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
let coordinator = ClaudeAdmissionCoordinator(manifest: ClaudeCompatibilityManifest(
    schemaVersion: 1, manifestVersion: "2026-01-01.1", families: [family], knownBadRules: []))

func report(resume: Bool, stage: ClaudeAdmissionEnforcementStage) -> String {
    let result = coordinator.evaluatePrelaunch(
        .resolved(identity: runtime, launchProfileKey: profileKey(resume: resume)), stage: stage)
    let finding = result.assessment.classification.durableCacheToken
    switch result.decision {
    case .admitUnrestricted: return "\(finding): start as requested"
    case .admitFull(let offered): return "\(finding): start, resume offered: \(offered.resume)"
    case .admitLimited(_, _, let limitations): return "\(finding): start, show \(limitations)"
    case .reject(.behaviorUnavailable): return "\(finding): do not start, not certified"
    case .reject(let reason): return "\(finding): do not start, \(reason)"
    }
}

print(report(resume: false, stage: .observeOnly)) // exactCertified: start as requested
print(report(resume: true, stage: .observeOnly))  // noExactMatch: start as requested
print(report(resume: false, stage: .enforceAll))  // exactCertified: start, resume offered: false
print(report(resume: true, stage: .enforceAll))   // noExactMatch: do not start, not certified
```

An admission before launch is not final. After `initialize`, pass the same identity and
key with the outcome of `ClaudeBehavioralValidator.validate` to `evaluatePostInitialize`.

## Requirements

- Swift tools 6.0, Swift 6 language mode with strict concurrency checking. Nearly every
  type is a `Sendable` value type. The one reference type,
  `ClaudeLifecycleDriftRecorder`, serializes its state behind a lock.
- macOS 27.0+ and iOS 27.0+. There are no process, filesystem, or AppKit dependencies,
  so both platforms build the whole package.
- Dependencies: none. It uses only Foundation and the CryptoKit system framework, which
  computes the SHA-256 digests behind the compatibility keys.

## Stability

Pre-1.0 (`0.x` beta). The public API may change between minor versions, so pin with
`.upToNextMinor`.

## Development

`swift build` and `swift test`. The test suite is fast and fully in-memory.

## Origin

Extracted from the RepoPrompt app (Apache-2.0).

## License

Apache License 2.0 — see [LICENSE](LICENSE).
