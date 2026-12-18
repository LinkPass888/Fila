import Foundation
@testable import FilaClient
import Testing

@Suite("Sandbox escape method")
struct SandboxEscapeModeTests {
    private func version(_ major: Int, _ minor: Int = 0) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
    }

    @Test
    func `Automatic tries worse_query first and falls back to hotd0g`() {
        #expect(SandboxEscapeMode.automatic.backends(on: version(26)) == [.worseQuery, .hotd0g])
        #expect(SandboxEscapeMode.automatic.backends(on: version(27, 3)) == [.worseQuery, .hotd0g])
        #expect(SandboxEscapeMode.automatic.backends(on: version(18)) == [.hotd0g])
        #expect(SandboxEscapeMode.automatic.backends(on: version(27, 4)) == [.hotd0g])
    }

    @Test
    func `Prefer hotd0g tries hotd0g first and falls back to worse_query`() {
        #expect(SandboxEscapeMode.preferHotd0g.backends(on: version(26)) == [.hotd0g, .worseQuery])
        #expect(SandboxEscapeMode.preferHotd0g.backends(on: version(27, 3)) == [.hotd0g, .worseQuery])
        #expect(SandboxEscapeMode.preferHotd0g.backends(on: version(18)) == [.hotd0g])
        #expect(SandboxEscapeMode.preferHotd0g.backends(on: version(27, 4)) == [.hotd0g])
    }

    @Test
    func `Only worse_query never falls back to hotd0g where worse_query exists`() {
        #expect(SandboxEscapeMode.worseQueryOnly.backends(on: version(26)) == [.worseQuery])
        #expect(SandboxEscapeMode.worseQueryOnly.backends(on: version(27, 3)) == [.worseQuery])
        // Systems without worse_query have no escape other than hotd0g.
        #expect(SandboxEscapeMode.worseQueryOnly.backends(on: version(18)) == [.hotd0g])
        #expect(SandboxEscapeMode.worseQueryOnly.backends(on: version(27, 4)) == [.hotd0g])
    }

    @Test
    func `Unsupported systems have no escape backend`() {
        for mode in SandboxEscapeMode.allCases {
            #expect(mode.backends(on: version(17)).isEmpty)
            #expect(mode.backends(on: version(28)).isEmpty)
        }
    }
}
