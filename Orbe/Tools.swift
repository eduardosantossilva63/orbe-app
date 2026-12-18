import Foundation
import SwiftUI
import UIKit
import UserNotifications
import PDFKit

// Ferramentas da Orbe ("as mãos"), no espírito do Jarvis de Windows e
// adaptadas ao que o iOS permite de verdade. Permissões começam TODAS
// desligadas; ações sensíveis pedem confirmação na tela. Nada aqui envia
// e-mail sozinho, fecha outros apps ou controla o sistema — o iOS não deixa.

enum OrbePermission: String, CaseIterable, Identifiable {
    case lembretes = "Lembretes e timers"
    case anotacoes = "Anotações"
    case internet = "Internet (sites e leitura de páginas)"
    case abrirApps = "Abrir outros apps"
    case emailArquivos = "E-mail pronto e arquivos"
    case camera = "Câmera e fotos (\"olha isso\")"
    case memoria = "Memória de fatos"

    var id: String { rawValue }

    var detalhe: String {
        switch self {
        case .lembretes: return "Criar lembretes e timers com notificação, mesmo com o app fechado."
        case .anotacoes: return "Guardar, listar e apagar anotações rápidas dentro do app."
        case .internet: return "Abrir sites, pesquisar no Google e ler/resumir páginas e PDFs da internet."
        case .abrirApps: return "Abrir WhatsApp, Spotify, YouTube, Mapas e afins. Fechar ou controlar outros apps o iOS não permite."
        case .emailArquivos: return "Deixar e-mail pronto para você revisar e enviar, e criar/compartilhar arquivos de texto."
        case .camera: return "Você mostra uma foto ou print e a Orbe explica o que vê."
        case .memoria: return "Guardar fatos sobre você no cérebro (precisa da memória KV ligada na Cloudflare)."
        }
    }

    var simbolo: String {
        switch self {
        case .lembretes: return "bell.badge"
        case .anotacoes: return "note.text"
        case .internet: return "globe"
        case .abrirApps: return "square.grid.2x2"
        case .emailArquivos: return "envelope"
        case .camera: return "camera"
        case .memoria: return "brain"
        }
    }
}

struct OrbeNote: Identifiable, Codable, Equatable {
    var id = UUID()
    var texto: String
    var criadaEm = Date()
}

struct OrbeReminder: Identifiable, Codable, Equatable {
    var id = UUID()
    var texto: String
    var disparaEm: Date
    var ehTimer = false
}

struct MailDraft: Identifiable {
    var id = UUID()
    var destinatario: String
    var assunto: String
    var corpo: String
}

struct PendingConfirmation: Identifiable {
    var id = UUID()
    var titulo: String
    var mensagem: String
}

@MainActor
final class ToolCenter: ObservableObject {
    @Published var permissions: [OrbePermission: Bool] = [:] {
        didSet { salvarPermissoes() }
    }
    @Published var notes: [OrbeNote] = [] { didSet { salvar(notes, chave: "orbe.notes.v1") } }
    @Published var reminders: [OrbeReminder] = [] { didSet { salvar(reminders, chave: "orbe.reminders.v1") } }
    @Published var pendingConfirmation: PendingConfirmation?
    @Published var mailDraft: MailDraft?
    @Published var shareItems: [Any]?
    @Published var showPhotoPicker = false
    @Published var showDocumentPicker = false
    @Published var lastNotice: String?

    /// A UI liga isto para enviar a foto escolhida à sessão ao vivo.
    var onPhotoChosen: ((Data) -> Void)?
    /// Cliente do cérebro, atualizado pela UI quando URL/token mudam.
    var brain = BrainClient(baseURL: "", token: "")

    private var confirmContinuation: CheckedContinuation<Bool, Never>?
    private var photoContinuation: CheckedContinuation<Data?, Never>?
    private var documentContinuation: CheckedContinuation<String?, Never>?

    init() {
        if let data = UserDefaults.standard.data(forKey: "orbe.permissions.v1"),
           let saved = try? JSONDecoder().decode([String: Bool].self, from: data) {
            for p in OrbePermission.allCases { permissions[p] = saved[p.rawValue] ?? false }
        } else {
            for p in OrbePermission.allCases { permissions[p] = false }
        }
        notes = carregar(chave: "orbe.notes.v1") ?? []
        reminders = (carregar(chave: "orbe.reminders.v1") ?? [])
            .filter { $0.disparaEm > Date() }
    }

    func permitido(_ p: OrbePermission) -> Bool { permissions[p] ?? false }

    func definir(_ p: OrbePermission, _ ligado: Bool) {
        permissions[p] = ligado
        if ligado && p == .lembretes {
            Task { await pedirPermissaoNotificacoes() }
        }
    }

    private func salvarPermissoes() {
        let dict = Dictionary(uniqueKeysWithValues: permissions.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(data, forKey: "orbe.permissions.v1")
        }
    }

    private func salvar<T: Encodable>(_ valor: T, chave: String) {
        if let data = try? JSONEncoder().encode(valor) {
            UserDefaults.standard.set(data, forKey: chave)
        }
    }

    private func carregar<T: Decodable>(chave: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: chave) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Declarações para o Gemini Live (function calling)

    static func declarations() -> [[String: Any]] {
        func ferramenta(_ nome: String, _ descricao: String,
                        _ props: [String: [String: String]] = [:],
                        obrigatorios: [String] = []) -> [String: Any] {
            var parametros: [String: Any] = [
                "type": "OBJECT",
                "properties": props.mapValues { ["type": $0["type"] ?? "STRING",
                                                 "description": $0["description"] ?? ""] },
            ]
            if !obrigatorios.isEmpty { parametros["required"] = obrigatorios }
            return ["name": nome, "description": descricao,
                    "behavior": "BLOCKING", "parameters": parametros]
        }
        let texto = { (d: String) in ["type": "STRING", "description": d] }
        let numero = { (d: String) in ["type": "NUMBER", "description": d] }

        return [
            ferramenta("data_hora", "Diz a data e a hora atuais no iPhone do Eduardo."),
            ferramenta("criar_lembrete",
                       "Cria um lembrete com notificação. Use minutos_a_partir_de_agora ou horario ISO 8601.",
                       ["texto": texto("O que lembrar"),
                        "minutos_a_partir_de_agora": numero("Daqui a quantos minutos"),
                        "horario": texto("Data/hora ISO 8601, ex. 2026-12-19T08:00:00-03:00")],
                       obrigatorios: ["texto"]),
            ferramenta("criar_timer", "Cria um timer com notificação ao terminar.",
                       ["minutos": numero("Duração em minutos"),
                        "rotulo": texto("Nome do timer, opcional")],
                       obrigatorios: ["minutos"]),
            ferramenta("listar_lembretes", "Lista lembretes e timers futuros."),
            ferramenta("cancelar_lembrete", "Cancela um lembrete pelo texto aproximado.",
                       ["texto": texto("Trecho do texto do lembrete")], obrigatorios: ["texto"]),
            ferramenta("anotar", "Guarda uma anotação rápida.",
                       ["texto": texto("Texto da anotação")], obrigatorios: ["texto"]),
            ferramenta("listar_anotacoes", "Lista as anotações guardadas."),
            ferramenta("apagar_anotacao", "Apaga uma anotação pelo texto aproximado (pede confirmação na tela).",
                       ["texto": texto("Trecho da anotação")], obrigatorios: ["texto"]),
            ferramenta("abrir_site", "Abre um site no Safari.",
                       ["url": texto("Endereço completo https://…")], obrigatorios: ["url"]),
            ferramenta("pesquisar_google", "Abre uma pesquisa no Google no Safari.",
                       ["consulta": texto("O que pesquisar")], obrigatorios: ["consulta"]),
            ferramenta("ler_pagina",
                       "Lê o texto de uma página ou PDF público da internet para você resumir. Não abre o Safari.",
                       ["url": texto("Endereço completo https://…")], obrigatorios: ["url"]),
            ferramenta("abrir_app",
                       "Abre outro app instalado: whatsapp, spotify, youtube, mapas, uber, 99, instagram, banco. Não fecha nem controla outros apps.",
                       ["app": texto("Nome do app")], obrigatorios: ["app"]),
            ferramenta("preparar_email",
                       "Deixa um e-mail pronto na tela para o Eduardo revisar e enviar. Nunca envia sozinho.",
                       ["destinatario": texto("E-mail de destino"),
                        "assunto": texto("Assunto"),
                        "corpo": texto("Texto do e-mail")],
                       obrigatorios: ["assunto", "corpo"]),
            ferramenta("criar_arquivo_texto",
                       "Cria um arquivo de texto e abre o compartilhamento para salvar/enviar.",
                       ["nome": texto("Nome do arquivo, sem extensão"),
                        "conteudo": texto("Conteúdo do arquivo")],
                       obrigatorios: ["nome", "conteudo"]),
            ferramenta("guardar_memoria",
                       "Guarda um fato importante sobre o Eduardo na memória de longo prazo.",
                       ["fato": texto("Fato curto, ex. 'Prefere estudar de manhã'")],
                       obrigatorios: ["fato"]),
            ferramenta("olhar_foto",
                       "Pede para o Eduardo escolher uma foto ou print; a imagem é enviada para você olhar e explicar."),
            ferramenta("ler_documento",
                       "Pede para o Eduardo escolher um documento (txt, md, csv, json ou PDF) e devolve o texto para você resumir."),
        ]
    }

    // MARK: - Execução

    private func negado(_ p: OrbePermission) -> [String: Any] {
        ["erro": "Permissão desligada: \(p.rawValue). Peça ao Eduardo para ligar em Configurações → Permissões, se ele quiser."]
    }

    func execute(name: String, args: [String: Any]) async -> [String: Any] {
        func str(_ chave: String) -> String { (args[chave] as? String) ?? "" }
        func num(_ chave: String) -> Double? {
            if let n = args[chave] as? NSNumber { return n.doubleValue }
            if let s = args[chave] as? String { return Double(s.replacingOccurrences(of: ",", with: ".")) }
            return nil
        }

        switch name {
        case "data_hora":
            let f = DateFormatter()
            f.locale = Locale(identifier: "pt_BR")
            f.dateStyle = .full
            f.timeStyle = .short
            return ["agora": f.string(from: Date())]

        case "criar_lembrete", "criar_timer":
            guard permitido(.lembretes) else { return negado(.lembretes) }
            let ehTimer = name == "criar_timer"
            let texto = ehTimer
                ? (str("rotulo").isEmpty ? "Timer terminou" : "Timer: \(str("rotulo"))")
                : str("texto")
            guard !texto.isEmpty else { return ["erro": "Faltou o texto do lembrete."] }
            var quando: Date?
            if let minutos = num(ehTimer ? "minutos" : "minutos_a_partir_de_agora"), minutos > 0 {
                quando = Date().addingTimeInterval(minutos * 60)
            } else if !str("horario").isEmpty {
                let iso = ISO8601DateFormatter()
                iso.formatOptions = [.withInternetDateTime]
                quando = iso.date(from: str("horario"))
            }
            guard let dispara = quando, dispara > Date() else {
                return ["erro": "Não entendi para quando é. Pergunte o horário ou daqui a quantos minutos."]
            }
            let lembrete = OrbeReminder(texto: texto, disparaEm: dispara, ehTimer: ehTimer)
            let ok = await agendar(lembrete)
            guard ok else {
                return ["erro": "As notificações estão desligadas para a Orbe nos Ajustes do iPhone."]
            }
            reminders.append(lembrete)
            reminders.sort { $0.disparaEm < $1.disparaEm }
            let f = DateFormatter()
            f.locale = Locale(identifier: "pt_BR")
            f.dateFormat = "dd/MM 'às' HH:mm"
            return ["ok": true, "lembrete": texto, "quando": f.string(from: dispara)]

        case "listar_lembretes":
            guard permitido(.lembretes) else { return negado(.lembretes) }
            reminders = reminders.filter { $0.disparaEm > Date() }
            let f = DateFormatter()
            f.locale = Locale(identifier: "pt_BR")
            f.dateFormat = "dd/MM HH:mm"
            return ["lembretes": reminders.map { "\($0.texto) — \(f.string(from: $0.disparaEm))" }]

        case "cancelar_lembrete":
            guard permitido(.lembretes) else { return negado(.lembretes) }
            let busca = str("texto").lowercased()
            guard let alvo = reminders.first(where: { $0.texto.lowercased().contains(busca) }) else {
                return ["erro": "Não achei esse lembrete."]
            }
            UNUserNotificationCenter.current()
                .removePendingNotificationRequests(withIdentifiers: [alvo.id.uuidString])
            reminders.removeAll { $0.id == alvo.id }
            return ["ok": true, "cancelado": alvo.texto]

        case "anotar":
            guard permitido(.anotacoes) else { return negado(.anotacoes) }
            let texto = str("texto")
            guard !texto.isEmpty else { return ["erro": "Anotação vazia."] }
            notes.insert(OrbeNote(texto: texto), at: 0)
            return ["ok": true, "anotado": texto]

        case "listar_anotacoes":
            guard permitido(.anotacoes) else { return negado(.anotacoes) }
            return ["anotacoes": notes.prefix(30).map(\.texto)]

        case "apagar_anotacao":
            guard permitido(.anotacoes) else { return negado(.anotacoes) }
            let busca = str("texto").lowercased()
            guard let alvo = notes.first(where: { $0.texto.lowercased().contains(busca) }) else {
                return ["erro": "Não achei essa anotação."]
            }
            let confirmado = await confirmar(
                titulo: "Apagar anotação?",
                mensagem: "\"\(alvo.texto)\"")
            guard confirmado else { return ["ok": false, "motivo": "Eduardo cancelou na tela."] }
            notes.removeAll { $0.id == alvo.id }
            return ["ok": true, "apagada": alvo.texto]

        case "abrir_site":
            guard permitido(.internet) else { return negado(.internet) }
            return abrirURL(str("url"))

        case "pesquisar_google":
            guard permitido(.internet) else { return negado(.internet) }
            let consulta = str("consulta")
            var componentes = URLComponents(string: "https://www.google.com/search")
            componentes?.queryItems = [URLQueryItem(name: "q", value: consulta)]
            guard let url = componentes?.url else { return ["erro": "Consulta inválida."] }
            return await abrir(url)

        case "ler_pagina":
            guard permitido(.internet) else { return negado(.internet) }
            do {
                let pagina = try await brain.lerPagina(url: str("url"))
                return ["titulo": pagina.titulo ?? "", "texto": pagina.texto]
            } catch {
                return ["erro": (error as? LocalizedError)?.errorDescription
                        ?? "Não consegui ler essa página."]
            }

        case "abrir_app":
            guard permitido(.abrirApps) else { return negado(.abrirApps) }
            return await abrirApp(str("app").lowercased())

        case "preparar_email":
            guard permitido(.emailArquivos) else { return negado(.emailArquivos) }
            mailDraft = MailDraft(destinatario: str("destinatario"),
                                  assunto: str("assunto"), corpo: str("corpo"))
            return ["ok": true,
                    "aviso": "E-mail pronto na tela. O Eduardo revisa e toca em enviar; você nunca envia sozinha."]

        case "criar_arquivo_texto":
            guard permitido(.emailArquivos) else { return negado(.emailArquivos) }
            let nome = str("nome").isEmpty ? "orbe" : str("nome")
            let arquivo = FileManager.default.temporaryDirectory
                .appendingPathComponent(nome).appendingPathExtension("txt")
            do {
                try str("conteudo").write(to: arquivo, atomically: true, encoding: .utf8)
                shareItems = [arquivo]
                return ["ok": true, "aviso": "Arquivo pronto na tela de compartilhamento."]
            } catch {
                return ["erro": "Não consegui criar o arquivo."]
            }

        case "guardar_memoria":
            guard permitido(.memoria) else { return negado(.memoria) }
            let fato = str("fato")
            guard !fato.isEmpty else { return ["erro": "Fato vazio."] }
            let ok = await brain.guardarMemoria(fato)
            return ok
                ? ["ok": true, "guardado": fato]
                : ["erro": "A memória do cérebro não respondeu. Talvez a KV ainda não esteja ligada na Cloudflare."]

        case "olhar_foto":
            guard permitido(.camera) else { return negado(.camera) }
            let dados = await pedirFoto()
            guard let dados else {
                return ["ok": false, "motivo": "Eduardo não escolheu foto agora."]
            }
            onPhotoChosen?(dados)
            return ["ok": true,
                    "aviso": "A foto foi enviada na conversa. Olhe e explique o que vê; se parecer golpe, avise."]

        case "ler_documento":
            guard permitido(.emailArquivos) else { return negado(.emailArquivos) }
            let texto = await pedirDocumento()
            guard let texto, !texto.isEmpty else {
                return ["ok": false, "motivo": "Nenhum documento legível foi escolhido."]
            }
            return ["texto": String(texto.prefix(20000))]

        default:
            return ["erro": "Ferramenta desconhecida: \(name)"]
        }
    }

    // MARK: - Confirmação e seletores (UI responde)

    func confirmar(titulo: String, mensagem: String) async -> Bool {
        await withCheckedContinuation { cont in
            confirmContinuation = cont
            pendingConfirmation = PendingConfirmation(titulo: titulo, mensagem: mensagem)
        }
    }

    func responderConfirmacao(_ sim: Bool) {
        pendingConfirmation = nil
        confirmContinuation?.resume(returning: sim)
        confirmContinuation = nil
    }

    private func pedirFoto() async -> Data? {
        await withCheckedContinuation { cont in
            photoContinuation = cont
            showPhotoPicker = true
        }
    }

    func fotoEscolhida(_ dados: Data?) {
        showPhotoPicker = false
        photoContinuation?.resume(returning: dados)
        photoContinuation = nil
    }

    private func pedirDocumento() async -> String? {
        await withCheckedContinuation { cont in
            documentContinuation = cont
            showDocumentPicker = true
        }
    }

    func documentoEscolhido(url: URL?) {
        showDocumentPicker = false
        var texto: String?
        if let url {
            let acessou = url.startAccessingSecurityScopedResource()
            defer { if acessou { url.stopAccessingSecurityScopedResource() } }
            if url.pathExtension.lowercased() == "pdf" {
                texto = PDFDocument(url: url)?.string
            } else {
                texto = try? String(contentsOf: url, encoding: .utf8)
            }
        }
        documentContinuation?.resume(returning: texto)
        documentContinuation = nil
    }

    // MARK: - Notificações

    func pedirPermissaoNotificacoes() async -> Bool {
        let centro = UNUserNotificationCenter.current()
        let ajustes = await centro.notificationSettings()
        if ajustes.authorizationStatus == .authorized { return true }
        return (try? await centro.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    private func agendar(_ lembrete: OrbeReminder) async -> Bool {
        guard await pedirPermissaoNotificacoes() else { return false }
        let conteudo = UNMutableNotificationContent()
        conteudo.title = lembrete.ehTimer ? "Orbe ⏰" : "Orbe 🔮"
        conteudo.body = lembrete.texto
        conteudo.sound = .default
        let intervalo = max(1, lembrete.disparaEm.timeIntervalSinceNow)
        let gatilho = UNTimeIntervalNotificationTrigger(timeInterval: intervalo, repeats: false)
        let pedido = UNNotificationRequest(identifier: lembrete.id.uuidString,
                                           content: conteudo, trigger: gatilho)
        do {
            try await UNUserNotificationCenter.current().add(pedido)
            return true
        } catch {
            return false
        }
    }

    func apagarLembrete(_ lembrete: OrbeReminder) {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [lembrete.id.uuidString])
        reminders.removeAll { $0.id == lembrete.id }
    }

    // MARK: - Abrir URLs e apps

    private func abrirURL(_ texto: String) -> [String: Any] {
        var t = texto.trimmingCharacters(in: .whitespaces)
        if !t.hasPrefix("http://") && !t.hasPrefix("https://") { t = "https://" + t }
        guard let url = URL(string: t) else { return ["erro": "Endereço inválido."] }
        Task { _ = await abrir(url) }
        return ["ok": true, "abrindo": t]
    }

    private func abrir(_ url: URL) async -> [String: Any] {
        let ok = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            UIApplication.shared.open(url, options: [:]) { sucesso in
                cont.resume(returning: sucesso)
            }
        }
        return ok ? ["ok": true] : ["erro": "Não consegui abrir isso no iPhone."]
    }

    private func abrirApp(_ nome: String) async -> [String: Any] {
        // Schemes públicos conhecidos. Se o app não estiver instalado, o iOS
        // recusa e a gente avisa — nunca prometemos controlar o outro app.
        let schemes: [String: String] = [
            "whatsapp": "whatsapp://",
            "spotify": "spotify://",
            "youtube": "youtube://",
            "mapas": "maps://",
            "maps": "maps://",
            "uber": "uber://",
            "99": "taxis99://",
            "instagram": "instagram://",
            "musica": "music://",
            "música": "music://",
            "apple music": "music://",
            "fotos": "photos-redirect://",
            "ajustes": "App-Prefs:",
            "configuracoes": "App-Prefs:",
            "configurações": "App-Prefs:",
        ]
        guard let scheme = schemes[nome], let url = URL(string: scheme) else {
            return ["erro": "Não sei abrir \"\(nome)\" por aqui. Sei: \(schemes.keys.sorted().joined(separator: ", "))."]
        }
        guard UIApplication.shared.canOpenURL(url) else {
            return ["erro": "Esse app não parece instalado ou não aceita abrir assim."]
        }
        return await abrir(url)
    }
}
