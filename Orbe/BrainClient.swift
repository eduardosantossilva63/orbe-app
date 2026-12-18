import Foundation

// Cliente do cérebro (Cloudflare Worker). A chave do Gemini nunca entra no
// app: o Worker guarda a chave e cunha um token temporário para a conversa
// ao vivo. Aqui só vai o token de acesso que o Eduardo inventou.

enum BrainError: LocalizedError {
    case enderecoInvalido
    case semAutorizacao
    case servidor(String)
    case rede

    var errorDescription: String? {
        switch self {
        case .enderecoInvalido:
            return "O endereço do cérebro está vazio ou inválido. Confere nas configurações."
        case .semAutorizacao:
            return "O cérebro recusou o token de acesso. Confere o token nas configurações."
        case .servidor(let msg):
            return msg
        case .rede:
            return "Não consegui falar com meu cérebro agora. Confere a internet e tenta de novo."
        }
    }
}

struct LiveTokenResponse: Decodable {
    var token: String
    var expiresAt: String?
    var model: String
    var wsUrl: String
}

struct PaginaLida: Decodable {
    var titulo: String?
    var texto: String
    var url: String?
}

struct BrainClient {
    var baseURL: String
    var token: String

    private var base: String? {
        var b = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        guard b.hasPrefix("http://") || b.hasPrefix("https://") else { return nil }
        return b
    }

    var configurado: Bool { base != nil && !token.isEmpty }

    private func request(_ path: String, method: String = "POST",
                         body: [String: Any]? = nil,
                         timeout: TimeInterval = 60) throws -> URLRequest {
        guard let base, let url = URL(string: base + path) else {
            throw BrainError.enderecoInvalido
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    private func send(_ req: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw BrainError.rede
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw BrainError.semAutorizacao }
        guard (200..<300).contains(code) else {
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let msg = json["error"] as? String, !msg.isEmpty {
                throw BrainError.servidor(msg)
            }
            throw BrainError.servidor("O cérebro respondeu com código \(code). Tenta de novo já já.")
        }
        return data
    }

    func health() async throws -> [String: Any] {
        let data = try await send(try request("/health", method: "GET", timeout: 20))
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    func chat(message: String, history: [[String: String]]) async throws -> String {
        let data = try await send(try request(
            "/chat", body: ["message": message, "history": history]))
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return json?["reply"] as? String ?? "Resposta vazia do servidor."
    }

    func liveToken(voice: String, systemInstruction: String,
                   tools: [[String: Any]],
                   resumeHandle: String?) async throws -> LiveTokenResponse {
        var body: [String: Any] = [
            "voice": voice,
            "systemInstruction": systemInstruction,
            "tools": [["functionDeclarations": tools], ["googleSearch": [String: Any]()]],
        ]
        if let resumeHandle, !resumeHandle.isEmpty {
            body["resumeHandle"] = resumeHandle
        }
        let data = try await send(try request(
            "/live-token", body: body, timeout: 30))
        do {
            return try JSONDecoder().decode(LiveTokenResponse.self, from: data)
        } catch {
            throw BrainError.servidor("O cérebro mandou um token estranho. Atualiza o código do Worker e tenta de novo.")
        }
    }

    func lerPagina(url: String) async throws -> PaginaLida {
        let data = try await send(try request(
            "/ler-pagina", body: ["url": url], timeout: 45))
        do {
            return try JSONDecoder().decode(PaginaLida.self, from: data)
        } catch {
            throw BrainError.servidor("Não consegui ler essa página agora.")
        }
    }

    func memoria() async -> [String] {
        guard let req = try? request("/memory", method: "GET", timeout: 20),
              let data = try? await send(req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let facts = json["facts"] as? [String] else { return [] }
        return facts
    }

    func guardarMemoria(_ fato: String) async -> Bool {
        guard let req = try? request("/memory", body: ["fact": fato], timeout: 20) else {
            return false
        }
        return (try? await send(req)) != nil
    }
}
