import Foundation

struct MagpieModel: Decodable, Identifiable {
    struct Modalities: Decodable {
        let input: [String]?
        let output: [String]?
    }

    let id: String
    let displayName: String?
    let modalities: Modalities?

    var title: String {
        guard let displayName, !displayName.isEmpty, displayName != id else { return id }
        guard let separator = id.lastIndex(of: "/") else { return displayName }
        return "\(displayName) · \(id[..<separator])"
    }

    var supportsText: Bool {
        modalities?.input?.contains("text") != false && modalities?.output?.contains("text") != false
    }
}

struct MagpieClient {
    static let shared = MagpieClient()
    static let defaultPort = 3425
    static let portPreferenceKey = "magpieGatewayPort"
    static let modelPreferenceKey = "magpieTextModelID"

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: LocalGatewayDelegate(), delegateQueue: nil)
    }()

    func models(port: Int) async throws -> [MagpieModel] {
        let request = try request(path: "models", port: port, timeout: 5)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let data = try await responseData(for: request)
        guard let catalog = try? decoder.decode(ModelCatalog.self, from: data) else {
            throw MagpieError.invalidResponse
        }
        var seen: Set<String> = []
        return catalog.data.filter { !$0.id.isEmpty && $0.supportsText && seen.insert($0.id).inserted }
    }

    func respond(to prompt: String, modelID: String, port: Int) async throws -> String {
        var request = try request(path: "responses", port: port, timeout: 90)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = ResponsesRequest(model: modelID, input: [.init(content: [.init(text: prompt)])])
        request.httpBody = try JSONEncoder().encode(body)

        let data = try await responseData(for: request)
        guard let response = try? JSONDecoder().decode(ResponsesOutput.self, from: data) else {
            throw MagpieError.invalidResponse
        }
        guard response.status == nil || response.status == "completed" else {
            throw MagpieError.incompleteReply
        }
        let text = response.output.filter { $0.type == "message" && $0.phase != "commentary" }
            .flatMap { $0.content ?? [] }
            .filter { $0.type == "output_text" }
            .compactMap(\.text)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw MagpieError.incompleteReply }
        return text
    }

    private func request(path: String, port: Int, timeout: TimeInterval) throws -> URLRequest {
        guard (1...65535).contains(port), let url = URL(string: "http://127.0.0.1:\(port)/v1/\(path)") else {
            throw MagpieError.invalidPort
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("YanYe", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func responseData(for request: URLRequest) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw MagpieError.timedOut
            default: throw MagpieError.gatewayUnavailable
            }
        }
        guard let http = response as? HTTPURLResponse else { throw MagpieError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw MagpieError.httpStatus(http.statusCode) }
        return data
    }

    private struct ModelCatalog: Decodable {
        let data: [MagpieModel]
    }

    private struct ResponsesRequest: Encodable {
        struct Message: Encodable {
            struct Content: Encodable {
                let type = "input_text"
                let text: String
            }

            let role = "user"
            let content: [Content]
        }

        let model: String
        let input: [Message]
        let store = false
    }

    private struct ResponsesOutput: Decodable {
        struct Item: Decodable {
            struct Content: Decodable {
                let type: String
                let text: String?
            }

            let type: String
            let phase: String?
            let content: [Content]?
        }

        let status: String?
        let output: [Item]
    }
}

private final class LocalGatewayDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private enum MagpieError: LocalizedError {
    case invalidPort, gatewayUnavailable, timedOut, invalidResponse, incompleteReply
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidPort: "请输入 1–65535 之间的本机端口。"
        case .gatewayUnavailable: "无法连接 Magpie。请打开 Magpie 并检查本机网关端口。"
        case .timedOut: "Magpie 响应超时，请重试。"
        case .invalidResponse: "本机网关返回了无法识别的响应，请检查 Magpie 和端口。"
        case .incompleteReply: "模型没有返回完整的文本，请重试或换一个模型。"
        case .httpStatus(429): "Magpie 或模型服务暂时限流，请稍后重试。"
        case .httpStatus(let code): "Magpie 返回 HTTP \(code)。请检查网关或所选模型的配置。"
        }
    }
}
