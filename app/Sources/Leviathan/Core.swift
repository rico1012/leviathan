import CLeviathan
import Foundation

struct CoreError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct Envelope<T: Decodable>: Decodable {
    let ok: T?
    let error: String?
}

/// Bridge to the Rust core. Calls run off the main thread.
enum Core {
    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }

    static func call<T: Decodable>(_ method: String, _ params: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        let data = try JSONSerialization.data(withJSONObject: params)
        let json = String(decoding: data, as: UTF8.self)
        return try await Task.detached(priority: .userInitiated) {
            guard let raw = method.withCString({ m in json.withCString { p in lev_call(m, p) } }) else {
                throw CoreError(message: "core returned no data")
            }
            defer { lev_free(raw) }
            let bytes = Data(bytes: raw, count: strlen(raw))
            let env = try decoder().decode(Envelope<T>.self, from: bytes)
            if let e = env.error { throw CoreError(message: e) }
            guard let ok = env.ok else { throw CoreError(message: "empty response for \(method)") }
            return ok
        }.value
    }
}
