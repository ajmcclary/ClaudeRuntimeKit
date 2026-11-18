import XCTest
import ClaudeRuntimeKit

/// Pins which Claude Code CLI error texts are treated as abort/interrupt
/// artifacts (suppressed) versus real failures (shown to the user).
final class ClaudeAbortArtifactFilterTests: XCTestCase {
	private func suppressed(_ message: String) -> Bool {
		ClaudeAbortArtifactFilter.shouldSuppressUserFacingError(message)
	}

	func testSuppressesJSONParseNoiseFromATruncatedCLIStream() {
		XCTAssertTrue(suppressed("JSON Parse error: Unrecognized token '/'"))
		XCTAssertTrue(suppressed("SyntaxError: Unexpected end of input\n  at <parse> (:0)"))
		XCTAssertTrue(suppressed("SyntaxError: bad input at /$bunfs/root/src/entrypoints/cli.js:12:3"))
		XCTAssertTrue(suppressed("json parse error at parse (native)"))
	}

	func testDoesNotSuppressAParseErrorWithoutACLIFingerprint() {
		XCTAssertFalse(suppressed("JSON Parse error in your settings.json at line 4"))
	}

	func testSuppressesNonFatalLockContention() {
		XCTAssertTrue(suppressed("Non-fatal: lock acquisition failed for ~/.claude/session.lock"))
		XCTAssertFalse(suppressed("Lock acquisition failed"))
	}

	func testSuppressesAbortMessages() {
		XCTAssertTrue(suppressed("AbortError: The operation was aborted."))
		XCTAssertTrue(suppressed("the operation was aborted"))
		XCTAssertTrue(suppressed("Request was aborted."))
	}

	func testSuppressesInternalDiagnostics() {
		XCTAssertTrue(suppressed("[EDE_DIAGNOSTIC] stream closed"))
		XCTAssertTrue(suppressed("Internal diagnostic: queue drained"))
	}

	func testMatchingIsCaseAndWhitespaceInsensitive() {
		XCTAssertTrue(suppressed("   ABORTERROR \n"))
		XCTAssertTrue(suppressed("\n[ede_diagnostic] x"))
	}

	func testKeepsRealFailuresAndEmptyText() {
		XCTAssertFalse(suppressed(""))
		XCTAssertFalse(suppressed("   \n"))
		XCTAssertFalse(suppressed("API Error: 529 Overloaded"))
		XCTAssertFalse(suppressed("Invalid API key · Please run /login"))
	}
}
