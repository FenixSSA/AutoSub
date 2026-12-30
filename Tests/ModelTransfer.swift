import Foundation
import CryptoKit

private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fixture.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        switch url.path {
        case "/offline":
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        case "/slow":
            // Remain pending until cancelled by URLSession.
            return
        case "/model":
            guard let file = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                 headerFields: ["Content-Length": String(data.count)]) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for offset in stride(from: 0, to: data.count, by: 65_536) {
                client?.urlProtocol(self, didLoad: data.subdata(in: offset..<min(offset + 65_536, data.count)))
            }
            client?.urlProtocolDidFinishLoading(self)
        default:
            let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

@main struct ModelTransferVerification {
    static func main() async {
        do {
            try await run()
        } catch {
            fputs("FAIL \(error)\n", stderr)
            exit(1)
        }
    }

    static func run() async throws {
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let root = fixture.deletingLastPathComponent().appendingPathComponent("transfer-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = try Data(contentsOf: fixture)
        let sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let correct = ModelAsset(id: "vad.onnx", file: "test", bytes: Int64(bytes.count), sha256: sha, languages: [])
        let wrong = ModelAsset(id: "vad.onnx", file: "test", bytes: Int64(bytes.count),
                               sha256: String(repeating: "0", count: 64), languages: [])
        var modelURL = URLComponents(string: "https://fixture.invalid/model")!
        modelURL.queryItems = [URLQueryItem(name: "file", value: fixture.path)]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureProtocol.self]
        try await ModelFiles.install(correct, from: modelURL.url!, in: root, configuration: configuration) { _ in }
        guard ModelFiles.available(correct, in: root) else { throw ModelError.storage }
        print("PASS verified bytes installed atomically")

        do {
            try await ModelFiles.install(wrong, from: modelURL.url!, in: root, configuration: configuration) { _ in }
            throw ModelError.storage
        } catch ModelError.checksum { print("PASS incorrect SHA-256 rejected") }

        do {
            try await ModelFiles.install(wrong, from: URL(string: "https://fixture.invalid/missing")!,
                                         in: root, configuration: configuration) { _ in }
            throw ModelError.storage
        } catch ModelError.http(404) { print("PASS missing remote package") }

        do {
            try await ModelFiles.install(wrong, from: URL(string: "https://fixture.invalid/offline")!,
                                         in: root, configuration: configuration) { _ in }
            throw ModelError.storage
        } catch let error as URLError where error.code == .notConnectedToInternet { print("PASS network failure") }

        let pending = Task {
            try await ModelFiles.install(wrong, from: URL(string: "https://fixture.invalid/slow")!,
                                         in: root, configuration: configuration) { _ in }
        }
        pending.cancel()
        do {
            try await pending.value
            throw ModelError.storage
        } catch let error as URLError where error.code == .cancelled {
            print("PASS download cancellation")
        } catch is CancellationError {
            print("PASS download cancellation")
        }

        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        guard files == [correct.storageName] else { throw ModelError.storage }
        print("PASS failures and cancellation clean staging area")
        try ModelFiles.delete(correct, in: root, protecting: nil)
        guard !ModelFiles.available(correct, in: root) else { throw ModelError.storage }
        print("PASS unused model can be deleted")
    }
}
