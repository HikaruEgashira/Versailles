import Foundation
import Testing

@Suite("TinyApp test helper")
struct TinyAppTests {
    @Test func failingRunDoesNotRetryAndReportsExitCodeAndStderr() throws {
        let folder = try TinyApp.temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let counter = folder.appending(path: "count.txt")
        let script = """
        echo x >> "\(counter.path)"
        echo "bad arg" >&2
        exit 7
        """
        let error = try #require(throws: TinyApp.CommandFailure.self) {
            try TinyApp.run("/bin/sh", ["-c", script], timeout: 5)
        }
        let runs = try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count
        #expect(runs == 1)
        #expect(!error.timedOut)
        #expect(error.description.contains("status 7"))
        #expect(error.description.contains("bad arg"))
    }

    @Test func createImageRemovesPartialFileAndRetriesOnceOnError() throws {
        let folder = try TinyApp.temporary()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "files", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let image = folder.appending(path: "image.dmg")
        let counter = folder.appending(path: "count.txt")
        let tool = folder.appending(path: "fake-hdiutil")
        let script = """
        #!/bin/sh
        echo x >> "\(counter.path)"
        for last; do :; done
        if [ -e "$last" ]; then
            echo "partial image left behind" >&2
            exit 9
        fi
        echo "partial" > "$last"
        echo "resource busy" >&2
        exit 1
        """
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)

        let error = try #require(throws: TinyApp.CommandFailure.self) {
            try TinyApp.createImage(from: source, at: image, timeout: 5, tool: tool.path)
        }
        let runs = try String(contentsOf: counter, encoding: .utf8).split(separator: "\n").count
        #expect(runs == 2)
        #expect(error.description.contains("status 1"))
        #expect(error.description.contains("resource busy"))
        #expect(error.description.contains("2 attempts"))
    }
}
