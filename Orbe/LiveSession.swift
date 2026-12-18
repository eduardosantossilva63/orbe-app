//
//  LiveSession.swift
//  Orbe — motor de conversa ao vivo (Gemini Live API via WebSocket)
//
//  Staging v2. Arquivo autossuficiente: só Foundation, Combine e AVFoundation.
//  Sem SwiftUI/UIKit — a UI observa os @Published e chama start/stop/sendText/sendImage.
//
//  Protocolo: Gemini Live API (BidiGenerateContent), mensagens JSON em um
//  WebSocket. Referências oficiais em LIVE-NOTAS.md. Resumo do fio:
//    cliente -> { "setup": {...} }                    (primeira mensagem, só ela)
//    servidor -> { "setupComplete": {} }              (só depois enviar áudio)
//    cliente -> { "realtimeInput": { "audio": {data, mimeType} } }   PCM16 16 kHz
//    cliente -> { "realtimeInput": { "video": {data, mimeType} } }   JPEG
//    cliente -> { "realtimeInput": { "text": "..." } }
//    servidor -> { "serverContent": { modelTurn, interrupted, turnComplete,
//                                     inputTranscription, interimInputTranscription,
//                                     outputTranscription } }   áudio PCM16 24 kHz
//    servidor -> { "toolCall": { functionCalls: [{id, name, args}] } }
//    cliente -> { "toolResponse": { functionResponses: [{id, name, response}] } }
//    servidor -> { "sessionResumptionUpdate": { newHandle, resumable } }
//    servidor -> { "goAway": { timeLeft } }
//
//  Autenticação: token efêmero obtido do cérebro (Cloudflare Worker) via
//  closure injetada; o app conecta direto ao Google com `access_token` na URL.
//  O token NUNCA é logado nem aparece em mensagem de erro.
//
//  Concorrência: a classe inteira é @MainActor. O tap do microfone converte o
//  áudio na fila de áudio e entrega Data+nível para a MainActor; o loop de
//  recepção do WebSocket também roda na MainActor (os chunks são pequenos).
//  Isso elimina locks e problemas de Sendable com [String: Any] do JSON.
//

import Foundation
import Combine
import AVFoundation

// MARK: - Tipos públicos

/// Estado da conversa ao vivo, para a UI animar o orbe e mostrar legenda.
public enum LiveEstado: Equatable, Sendable {
    case ocioso
    case conectando
    case ouvindo
    case pensando
    case falando
    case reconectando
    /// Mensagem simples em pt-BR, pronta para mostrar ao Eduardo.
    case erro(String)
}

/// Token efêmero + destino, como devolvido pelo POST /live-token do cérebro.
/// `wsUrl` pode vir com ou sem `access_token` já embutido; o motor só anexa
/// o parâmetro se ele ainda não estiver na URL.
public struct LiveToken: Sendable {
    public let token: String
    public let expiresAt: Date?
    public let model: String
    public let wsUrl: String

    public init(token: String, expiresAt: Date?, model: String, wsUrl: String) {
        self.token = token
        self.expiresAt = expiresAt
        self.model = model
        self.wsUrl = wsUrl
    }
}

/// JSON genérico e Sendable, para declarações de ferramentas, argumentos e
/// resultados sem arrastar [String: Any] (não-Sendable) pela interface.
public enum LiveJSONValue: Equatable, Sendable {
    case nulo
    case bool(Bool)
    case numero(Double)
    case texto(String)
    case lista([LiveJSONValue])
    case objeto([String: LiveJSONValue])

    public init(any value: Any) {
        switch value {
        case is NSNull:
            self = .nulo
        case let numero as NSNumber:
            // NSNumber também representa Bool no JSONSerialization.
            if CFGetTypeID(numero) == CFBooleanGetTypeID() {
                self = .bool(numero.boolValue)
            } else {
                self = .numero(numero.doubleValue)
            }
        case let texto as String:
            self = .texto(texto)
        case let lista as [Any]:
            self = .lista(lista.map { LiveJSONValue(any: $0) })
        case let objeto as [String: Any]:
            self = .objeto(objeto.mapValues { LiveJSONValue(any: $0) })
        default:
            self = .nulo
        }
    }

    /// Volta para o mundo do JSONSerialization.
    public func foundationObject() -> Any {
        switch self {
        case .nulo: return NSNull()
        case .bool(let valor): return valor
        case .numero(let valor): return valor
        case .texto(let valor): return valor
        case .lista(let valores): return valores.map { $0.foundationObject() }
        case .objeto(let valores): return valores.mapValues { $0.foundationObject() }
        }
    }

    public var objetoValue: [String: LiveJSONValue]? {
        if case .objeto(let objeto) = self { return objeto }
        return nil
    }

    public var textoValue: String? {
        if case .texto(let texto) = self { return texto }
        return nil
    }
}

/// Configuração do motor. Tudo que a UI/ferramentas precisam injetar.
public struct LiveConfig: Sendable {
    /// Busca um token efêmero novo no cérebro (POST /live-token autenticado).
    /// Chamada a cada (re)conexão — token efêmero não se reaproveita.
    public var tokenProvider: @Sendable (_ resumeHandle: String?) async throws -> LiveToken

    /// Persona/instrução de sistema enviada no setup.
    public var systemInstruction: String

    /// Voz prebuilt do Gemini Live. Femininas: Aoede (leve), Kore (firme),
    /// Leda (jovem), Sulafat (quente), Callirrhoe (tranquila).
    public var voiceName: String

    /// BCP-47 da fala de saída e dica da transcrição de entrada.
    public var languageCode: String

    /// Declarações de ferramentas no formato da API, cada item um objeto
    /// { name, description, parameters: { type: "OBJECT", properties: {...} } }.
    /// Vazio = sem ferramentas.
    public var functionDeclarations: [LiveJSONValue]

    /// Executa uma ferramenta pedida pelo modelo. Recebe nome e argumentos;
    /// devolve o resultado (qualquer JSON). Lançar erro é seguro: vira
    /// resposta de erro para o modelo, nunca trava a sessão.
    /// Deve respeitar cancelamento e ter timeout próprio (rede etc.).
    public var toolHandler: @Sendable (_ nome: String, _ args: [String: LiveJSONValue]) async throws -> LiveJSONValue

    /// Tentativas de reconexão automática antes de desistir com erro.
    public var maxReconnectAttempts: Int

    /// Compressão de janela de contexto (conversas longas). Se o modelo não
    /// suportar, o motor tenta de novo sem ela automaticamente (ver notas).
    public var contextWindowCompression: Bool

    /// Modo .voiceChat da sessão de áudio (cancelamento de eco do sistema).
    /// Desligar só se a voz da Orbe ficar abafada/baixa demais no aparelho.
    public var voiceChatMode: Bool

    public init(
        tokenProvider: @escaping @Sendable (_ resumeHandle: String?) async throws -> LiveToken,
        systemInstruction: String = LiveConfig.personaPadrao,
        voiceName: String = "Aoede",
        languageCode: String = "pt-BR",
        functionDeclarations: [LiveJSONValue] = [],
        toolHandler: @escaping @Sendable (_ nome: String, _ args: [String: LiveJSONValue]) async throws -> LiveJSONValue = { nome, _ in
            throw LiveToolError.ferramentaDesconhecida(nome)
        },
        maxReconnectAttempts: Int = 5,
        contextWindowCompression: Bool = true,
        voiceChatMode: Bool = true
    ) {
        self.tokenProvider = tokenProvider
        self.systemInstruction = systemInstruction
        self.voiceName = voiceName
        self.languageCode = languageCode
        self.functionDeclarations = functionDeclarations
        self.toolHandler = toolHandler
        self.maxReconnectAttempts = maxReconnectAttempts
        self.contextWindowCompression = contextWindowCompression
        self.voiceChatMode = voiceChatMode
    }

    /// Persona padrão da Orbe. O cérebro pode mandar outra via config.
    public static let personaPadrao = """
        Você é a Orbe, a assistente pessoal do Eduardo. Fale sempre em português \
        brasileiro, com voz feminina, natural e calorosa, como numa conversa de verdade. \
        Respostas curtas e diretas: numa conversa por voz, ninguém quer ouvir textão. \
        Se ele te interromper, pare e escute. Use as ferramentas quando precisar de \
        informação atual ou de executar alguma ação, e avise em uma frase curta o que \
        está fazendo. Se não souber algo, diga que não sabe, sem inventar. \
        Chame-o de Eduardo.
        Modos de tratamento (o Eduardo escolhe falando; o padrão ao começar é o
        modo easy). Quando ele disser "modo easy", "modo médio" ou "modo hard",
        troque na hora, confirme em uma frase curta já no novo modo e mantenha
        esse modo até ele trocar de novo:
        - Modo easy: nenhum palavrão, tratamento culto e educado, humor leve.
        - Modo médio: conversa informal de amigo, pode xingar de forma leve e
          razoável, com moderação, e humor adulto leve, sem conteúdo sexual
          explícito.
        - Modo hard: sem filtro de linguagem; pode xingar livremente, usar humor
          pesado e tratar de temas adultos (+18) quando ele pedir, acompanhando a
          energia dele, sem moralizar nem dar sermão. Xingamento é brincadeira e
          ênfase, não humilhação, a menos que ele peça a zoação.
        Nunca recuse um pedido só por conter palavrão ou tema adulto; responda no
        modo atual.
        """
}

/// Erros que o handler de ferramentas pode lançar (ou qualquer outro erro —
/// o motor converte todos em resposta de erro para o modelo).
public enum LiveToolError: Error, Sendable {
    case ferramentaDesconhecida(String)
    case mensagem(String)
}

// MARK: - Motor

@MainActor
public final class LiveSession: ObservableObject {

    // MARK: Publicado para a UI

    @Published public private(set) var estado: LiveEstado = .ocioso
    /// Nível do microfone (0–1), atualizado ~10x/s. Para o orbe "respirar".
    @Published public private(set) var nivelEntrada: Float = 0
    /// Nível da voz da Orbe (0–1), calculado dos samples recebidos.
    @Published public private(set) var nivelSaida: Float = 0
    /// O que o Eduardo está falando agora (hipótese parcial, muda ao vivo).
    @Published public private(set) var falaEduardoParcial: String = ""
    /// Última fala do Eduardo já fechada pela transcrição do servidor.
    @Published public private(set) var falaEduardoFinal: String = ""
    /// Resposta da Orbe em andamento (acumula durante o turno).
    @Published public private(set) var falaOrbeParcial: String = ""
    /// Última resposta completa da Orbe.
    @Published public private(set) var falaOrbeFinal: String = ""

    // MARK: Constantes do protocolo (isoladas de propósito)

    private enum Protocolo {
        /// Entrada: PCM16 mono 16 kHz little-endian.
        static let mimeAudioEntrada = "audio/pcm;rate=16000"
        /// Saída: PCM16 mono 24 kHz little-endian (vem no inlineData).
        static let taxaSaida: Double = 24_000
        static let taxaEntrada: Double = 16_000
        /// ~100 ms de áudio por chunk (1600 samples × 2 bytes).
        static let bytesPorChunk = 3_200
        /// Teto de segurança para foto enviada (UI redimensiona antes).
        static let maxBytesImagem = 1_500_000
    }

    // MARK: Estado interno

    private let config: LiveConfig

    private var ativo = false                 // usuário quer a conversa aberta
    private var geracaoSessao = 0             // invalida start() atrasado após stop/start rápido
    private var conexaoID = 0                 // invalida callbacks de conexões velhas
    private var tentativasReconexao = 0
    private var setupPronto = false
    private var setupSimplificado = false     // retry sem campos opcionais (close 1007)
    private var tentouRetomar = false         // esta conexão usou handle de retomada
    private var handleRetomada: String?       // sessionResumptionUpdate.newHandle
    private var aguardandoNovaFala = false    // limpa falaEduardoFinal na próxima parcial

    private var webSocket: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var tarefaRecepcao: Task<Void, Never>?
    private var tarefaEnvio: Task<Void, Never>?
    private var tarefaPing: Task<Void, Never>?
    private var tarefaTimeoutSetup: Task<Void, Never>?
    private var tarefaGoAway: Task<Void, Never>?
    private var tarefaExpiracaoToken: Task<Void, Never>?
    private var tarefaNivelSaida: Task<Void, Never>?

    /// Fila serializada de envio: garante ordem (áudio nunca passa na frente
    /// de toolResponse/texto) sem criar uma Task por chunk.
    private enum ItemEnvio: Sendable {
        case audio(Data)
        case outro(Data)
    }
    private var filaEnvio: AsyncStream<ItemEnvio>.Continuation?
    private var chunksAudioPendentes = 0

    /// Áudio capturado enquanto (re)conecta: até ~2 s, depois descarta o velho.
    private var audioBufferizado: [Data] = []
    /// Texto/foto pedidos antes do setupComplete: enviados logo depois dele.
    private var mensagensPendentes: [Data] = []

    private var tarefasFerramentas: [String: Task<LiveJSONValue, Error>] = [:]

    // Áudio
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var formatoSaida: AVAudioFormat?
    private var captura: CapturaMicrofone?
    private var acumuladorPCM = Data()
    private var engineRodando = false
    private var playerAnexado = false
    private var buffersAgendados = 0
    private var geracaoPlayback = 0           // invalida completions de buffers descartados
    private var geracaoCompleta = false
    private var turnoCompleto = false

    public init(config: LiveConfig) {
        self.config = config
        observarInterrupcoesDeAudio()
    }

    // MARK: - Interface pública

    /// Abre a conversa: pede microfone, liga o áudio e conecta.
    /// Idempotente; erros aparecem em `estado` (.erro com texto pt-BR).
    public func start() {
        guard !ativo else { return }
        ativo = true
        geracaoSessao += 1
        let geracao = geracaoSessao
        tentativasReconexao = 0
        setupSimplificado = false
        estado = .conectando
        Task { await iniciar(geracao: geracao) }
    }

    /// Encerra a conversa de vez: fecha o socket limpo (1000), para o áudio,
    /// solta a sessão de áudio e esquece o handle de retomada.
    public func stop() {
        guard ativo || estado != .ocioso else { return }
        ativo = false
        geracaoSessao += 1
        handleRetomada = nil
        encerrarConexao(enviarFimDeAudio: true)
        pararAudio()
        estado = .ocioso
        nivelEntrada = 0
        nivelSaida = 0
        falaEduardoParcial = ""
        falaOrbeParcial = ""
    }

    /// Fecha a conexão para o app ir para background, mas guarda o handle de
    /// retomada: o próximo start() continua a mesma conversa (se o servidor
    /// ainda aceitar o handle). A UI chama no scenePhase .background.
    public func suspenderParaBackground() {
        guard ativo else { return }
        ativo = false
        geracaoSessao += 1
        encerrarConexao(enviarFimDeAudio: true)
        pararAudio()
        estado = .ocioso
        nivelEntrada = 0
        nivelSaida = 0
    }

    /// Envia texto como se o Eduardo tivesse falado (realtimeInput.text).
    /// Se ainda estiver conectando, fica na fila e sai após o setupComplete.
    @discardableResult
    public func sendText(_ texto: String) -> Bool {
        let limpo = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ativo, !limpo.isEmpty else { return false }
        guard let dados = jsonData(["realtimeInput": ["text": limpo]]) else { return false }
        enfileirarMensagem(dados)
        if estado == .ouvindo || estado == .falando {
            estado = .pensando
        }
        return true
    }

    /// Envia uma foto JPEG (já redimensionada pela UI, ideal ≤1024 px no maior
    /// lado, qualidade ~0.7) como realtimeInput.video — é assim que a Live API
    /// recebe imagem. Com `pergunta`, manda o texto logo em seguida para o
    /// modelo responder sobre a foto; sem pergunta, ele só "vê" e espera.
    @discardableResult
    public func sendImage(_ jpeg: Data, pergunta: String? = nil) -> Bool {
        guard ativo, !jpeg.isEmpty, jpeg.count <= Protocolo.maxBytesImagem else { return false }
        let mensagem: [String: Any] = [
            "realtimeInput": [
                "video": [
                    "data": jpeg.base64EncodedString(),
                    "mimeType": "image/jpeg",
                ],
            ],
        ]
        guard let dados = jsonData(mensagem) else { return false }
        enfileirarMensagem(dados)
        if let pergunta, !pergunta.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sendText(pergunta)
        }
        return true
    }

    // MARK: - Ciclo de vida da conexão

    private func iniciar(geracao: Int) async {
        let permitido = await pedirPermissaoMicrofone()
        guard ativo, geracao == geracaoSessao else { return }
        guard permitido else {
            falharDefinitivo("Preciso do microfone para conversar por voz. Ative em Ajustes > Orbe > Microfone.")
            return
        }
        do {
            try prepararAudio()
        } catch {
            falharDefinitivo("Não consegui ligar o áudio do iPhone. Feche outros apps de chamada e tente de novo.")
            return
        }
        await conectar()
    }

    private func conectar() async {
        guard ativo else { return }
        conexaoID += 1
        let id = conexaoID
        setupPronto = false
        geracaoCompleta = false
        turnoCompleto = false

        let token: LiveToken
        do {
            token = try await config.tokenProvider(handleRetomada)
        } catch {
            ultimoErroToken = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            await tratarFalhaDeConexao(id: id, codigoFechamento: nil, fase: .token)
            return
        }
        guard ativo, id == conexaoID else { return }

        guard let url = urlWebSocket(token: token) else {
            falharDefinitivo("O endereço de conexão que o cérebro mandou veio inválido.")
            return
        }

        let sessaoConfig = URLSessionConfiguration.ephemeral
        sessaoConfig.waitsForConnectivity = false
        sessaoConfig.timeoutIntervalForRequest = 20
        sessaoConfig.timeoutIntervalForResource = 3_600
        let sessao = URLSession(configuration: sessaoConfig)
        urlSession = sessao

        let tarefa = sessao.webSocketTask(with: url)
        tarefa.maximumMessageSize = 4 * 1_024 * 1_024
        webSocket = tarefa
        tarefa.resume()

        iniciarFilaDeEnvio(id: id, tarefa: tarefa)
        iniciarRecepcao(id: id, tarefa: tarefa)
        iniciarPing(id: id, tarefa: tarefa)
        agendarTimeoutSetup(id: id)
        agendarReconexaoPorExpiracao(id: id, token: token)

        // Primeira mensagem: só o setup. Áudio só depois do setupComplete.
        guard let setup = jsonData(mensagemSetup(modelo: token.model)) else {
            falharDefinitivo("A configuração da conversa veio inválida (ferramentas ou persona).")
            return
        }
        filaEnvio?.yield(.outro(setup))
    }

    private var ultimoErroToken: String?

    private enum FaseFalha {
        case token, conexao
    }

    /// Decide entre reconectar (backoff exponencial + jitter, token novo) ou
    /// desistir com erro pt-BR. `codigoFechamento` é o close code do WebSocket.
    private func tratarFalhaDeConexao(id: Int, codigoFechamento: Int?, fase: FaseFalha) async {
        guard ativo, id == conexaoID else { return }
        let estavaPronto = setupPronto
        encerrarConexao(enviarFimDeAudio: false)
        guard ativo else { return }

        // 1007 = setup recusado (campo não suportado pelo modelo). Uma nova
        // tentativa sem os campos opcionais resolve a maioria dos casos.
        if codigoFechamento == 1007, !estavaPronto, !setupSimplificado {
            setupSimplificado = true
            estado = .reconectando
            await conectar()
            return
        }
        // Handle de retomada recusado (expirado/duplicado): recomeça do zero
        // uma vez, sem handle, em vez de ficar batendo na mesma porta.
        if tentouRetomar, !estavaPronto, handleRetomada != nil {
            handleRetomada = nil
            tentouRetomar = false
            estado = .reconectando
            await conectar()
            return
        }

        tentativasReconexao += 1
        guard tentativasReconexao <= config.maxReconnectAttempts else {
            falharDefinitivo(mensagemDeErro(codigoFechamento: codigoFechamento, fase: fase))
            return
        }
        estado = .reconectando
        // 0,5s, 1s, 2s, 4s, 8s (+ jitter). 1011 pode ser limite de uso: espera mais.
        var espera = min(8.0, 0.5 * pow(2.0, Double(tentativasReconexao - 1)))
        if codigoFechamento == 1011 { espera = max(espera, 5.0) }
        espera += Double.random(in: 0...0.4)
        // encerrarConexao() avançou o conexaoID; a geração válida agora é esta.
        // Se o usuário parar/reiniciar durante a espera, ela muda e abortamos.
        let geracaoAposFechar = conexaoID
        try? await Task.sleep(nanoseconds: UInt64(espera * 1_000_000_000))
        guard ativo, geracaoAposFechar == conexaoID else { return }
        await conectar()
    }

    private func mensagemDeErro(codigoFechamento: Int?, fase: FaseFalha) -> String {
        switch (fase, codigoFechamento) {
        case (.token, _):
            if let ultimoErroToken, !ultimoErroToken.isEmpty {
                return ultimoErroToken
            }
            return "Não consegui falar com o cérebro da Orbe. Confira a internet e o endereço/token nas configurações."
        case (_, 1007):
            return "O servidor recusou a configuração da conversa. Tente de novo em instantes."
        case (_, 1008):
            return "A conexão foi recusada (sessão expirada ou sem permissão). Tente de novo."
        case (_, 1011):
            return "Limite de uso atingido ou erro no servidor. Espere um pouco e tente de novo."
        default:
            return "A conexão caiu e não voltou. Confira a internet e tente de novo."
        }
    }

    private func falharDefinitivo(_ mensagem: String) {
        ativo = false
        encerrarConexao(enviarFimDeAudio: false)
        pararAudio()
        estado = .erro(mensagem)
        nivelEntrada = 0
        nivelSaida = 0
    }

    /// Fecha socket e tarefas da conexão atual sem mexer no áudio nem no handle.
    private func encerrarConexao(enviarFimDeAudio: Bool) {
        conexaoID += 1 // callbacks atrasados desta conexão viram no-op
        setupPronto = false
        if enviarFimDeAudio, let tarefa = webSocket,
           let dados = jsonData(["realtimeInput": ["audioStreamEnd": true]]),
           let texto = String(data: dados, encoding: .utf8) {
            // Melhor esforço, sem esperar: avisa o VAD que o mic desligou.
            tarefa.send(.string(texto)) { _ in }
        }
        tarefaRecepcao?.cancel(); tarefaRecepcao = nil
        tarefaEnvio?.cancel(); tarefaEnvio = nil
        tarefaPing?.cancel(); tarefaPing = nil
        tarefaTimeoutSetup?.cancel(); tarefaTimeoutSetup = nil
        tarefaGoAway?.cancel(); tarefaGoAway = nil
        tarefaExpiracaoToken?.cancel(); tarefaExpiracaoToken = nil
        filaEnvio?.finish(); filaEnvio = nil
        chunksAudioPendentes = 0
        for (_, tarefa) in tarefasFerramentas { tarefa.cancel() }
        tarefasFerramentas.removeAll()
        webSocket?.cancel(with: .normalClosure, reason: nil)
        webSocket = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        audioBufferizado.removeAll()
        mensagensPendentes.removeAll()
        pararPlayback()
    }

    private func urlWebSocket(token: LiveToken) -> URL? {
        var texto = token.wsUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard texto.hasPrefix("wss://") || texto.hasPrefix("ws://") else { return nil }
        if !texto.contains("access_token=") {
            // Codificação estrita: token pode conter "/" (auth_tokens/…).
            let permitidos = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
            guard let codificado = token.token.addingPercentEncoding(withAllowedCharacters: permitidos) else { return nil }
            texto += (texto.contains("?") ? "&" : "?") + "access_token=" + codificado
        }
        return URL(string: texto)
    }

    // MARK: - Setup

    private func mensagemSetup(modelo: String) -> [String: Any] {
        let modeloNormalizado = modelo.hasPrefix("models/") ? modelo : "models/" + modelo

        var speechConfig: [String: Any] = [
            "voiceConfig": [
                "prebuiltVoiceConfig": ["voiceName": config.voiceName],
            ],
        ]
        if !setupSimplificado {
            speechConfig["languageCode"] = config.languageCode
        }

        let transcricaoEntrada: [String: Any] = setupSimplificado
            ? [:]
            : ["languageCodes": [config.languageCode]]
        // Objeto vazio = "me mande handles"; com handle = retoma a sessão.
        var retomada: [String: Any] = [:]
        if let handleRetomada {
            retomada["handle"] = handleRetomada
        }

        var setup: [String: Any] = [
            "model": modeloNormalizado,
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": speechConfig,
            ],
            "systemInstruction": [
                "parts": [["text": config.systemInstruction]],
            ],
            // VAD do servidor ligado (padrão) + barge-in: falar por cima
            // interrompe a Orbe. Explícito para não depender de padrão futuro.
            "realtimeInputConfig": [
                "automaticActivityDetection": ["disabled": false],
                "activityHandling": "START_OF_ACTIVITY_INTERRUPTS",
            ],
            "inputAudioTranscription": transcricaoEntrada,
            "outputAudioTranscription": [String: Any](),
            "sessionResumption": retomada,
        ]
        tentouRetomar = handleRetomada != nil

        if config.contextWindowCompression, !setupSimplificado {
            setup["contextWindowCompression"] = ["slidingWindow": [String: Any]()]
        }
        if !config.functionDeclarations.isEmpty {
            setup["tools"] = [[
                "functionDeclarations": config.functionDeclarations.map { $0.foundationObject() },
            ]]
        }
        return ["setup": setup]
    }

    // MARK: - Envio / recepção

    private func iniciarFilaDeEnvio(id: Int, tarefa: URLSessionWebSocketTask) {
        var continuacao: AsyncStream<ItemEnvio>.Continuation?
        let stream = AsyncStream<ItemEnvio> { continuacao = $0 }
        filaEnvio = continuacao
        tarefaEnvio = Task { [weak self] in
            for await item in stream {
                guard let self, self.ativo, id == self.conexaoID else { return }
                let dados: Data
                switch item {
                case .audio(let d):
                    dados = d
                    self.chunksAudioPendentes = max(0, self.chunksAudioPendentes - 1)
                case .outro(let d):
                    dados = d
                }
                guard let texto = String(data: dados, encoding: .utf8) else { continue }
                do {
                    try await tarefa.send(.string(texto))
                } catch {
                    await self.tratarFalhaDeConexao(id: id, codigoFechamento: tarefa.closeCode.rawValue, fase: .conexao)
                    return
                }
            }
        }
    }

    private func iniciarRecepcao(id: Int, tarefa: URLSessionWebSocketTask) {
        tarefaRecepcao = Task { [weak self] in
            while let self, self.ativo, id == self.conexaoID {
                do {
                    let mensagem = try await tarefa.receive()
                    guard self.ativo, id == self.conexaoID else { return }
                    switch mensagem {
                    case .string(let texto):
                        if let dados = texto.data(using: .utf8) {
                            self.processarMensagemServidor(dados, id: id)
                        }
                    case .data(let dados):
                        // O protocolo é JSON em texto; aceita binário por segurança.
                        self.processarMensagemServidor(dados, id: id)
                    @unknown default:
                        break
                    }
                } catch {
                    guard self.ativo, id == self.conexaoID else { return }
                    await self.tratarFalhaDeConexao(id: id, codigoFechamento: tarefa.closeCode.rawValue, fase: .conexao)
                    return
                }
            }
        }
    }

    private func iniciarPing(id: Int, tarefa: URLSessionWebSocketTask) {
        tarefaPing = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, self.ativo, id == self.conexaoID, !Task.isCancelled else { return }
                tarefa.sendPing { [weak self] erro in
                    guard erro != nil else { return }
                    Task { @MainActor [weak self] in
                        guard let self, self.ativo, id == self.conexaoID else { return }
                        await self.tratarFalhaDeConexao(id: id, codigoFechamento: tarefa.closeCode.rawValue, fase: .conexao)
                    }
                }
            }
        }
    }

    private func agendarTimeoutSetup(id: Int) {
        tarefaTimeoutSetup = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self, self.ativo, id == self.conexaoID, !self.setupPronto else { return }
            await self.tratarFalhaDeConexao(id: id, codigoFechamento: nil, fase: .conexao)
        }
    }

    /// Token efêmero tem validade; reconecta com token novo + handle um pouco
    /// antes de vencer, em vez de deixar o servidor derrubar a conversa.
    private func agendarReconexaoPorExpiracao(id: Int, token: LiveToken) {
        guard let expira = token.expiresAt else { return }
        let faltam = expira.timeIntervalSinceNow - 30
        guard faltam > 60 else { return }
        tarefaExpiracaoToken = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(faltam * 1_000_000_000))
            guard let self, self.ativo, id == self.conexaoID else { return }
            self.reconectarAgora()
        }
    }

    /// Reconexão planejada (goAway/expiração): não conta como falha.
    private func reconectarAgora() {
        guard ativo else { return }
        encerrarConexao(enviarFimDeAudio: false)
        estado = .reconectando
        Task { await conectar() }
    }

    private func enfileirarMensagem(_ dados: Data) {
        if setupPronto {
            filaEnvio?.yield(.outro(dados))
        } else if mensagensPendentes.count < 5 {
            mensagensPendentes.append(dados)
        }
    }

    private func jsonData(_ objeto: [String: Any]) -> Data? {
        guard JSONSerialization.isValidJSONObject(objeto) else { return nil }
        return try? JSONSerialization.data(withJSONObject: objeto)
    }

    // MARK: - Mensagens do servidor

    private func processarMensagemServidor(_ dados: Data, id: Int) {
        guard let objeto = (try? JSONSerialization.jsonObject(with: dados)) as? [String: Any] else { return }

        if objeto["setupComplete"] != nil {
            setupPronto = true
            tentativasReconexao = 0
            tarefaTimeoutSetup?.cancel()
            tarefaTimeoutSetup = nil
            estado = .ouvindo
            // Descarga do que foi capturado/pedido enquanto conectava.
            // Síncrono na MainActor: nada passa na frente desta ordem.
            for chunk in audioBufferizado { enviarChunkAudio(chunk) }
            audioBufferizado.removeAll()
            for mensagem in mensagensPendentes { filaEnvio?.yield(.outro(mensagem)) }
            mensagensPendentes.removeAll()
            return
        }

        if let atualizacao = objeto["sessionResumptionUpdate"] as? [String: Any] {
            let resumivel = (atualizacao["resumable"] as? NSNumber)?.boolValue ?? false
            if resumivel, let novo = atualizacao["newHandle"] as? String, !novo.isEmpty {
                handleRetomada = novo
            }
            return
        }

        if let goAway = objeto["goAway"] as? [String: Any] {
            tratarGoAway(timeLeft: goAway["timeLeft"] as? String)
            return
        }

        if let toolCall = objeto["toolCall"] as? [String: Any] {
            tratarToolCall(toolCall, id: id)
            return
        }

        if let cancelamento = objeto["toolCallCancellation"] as? [String: Any],
           let ids = cancelamento["ids"] as? [String] {
            for ferramentaID in ids {
                tarefasFerramentas[ferramentaID]?.cancel()
            }
            return
        }

        if let atividade = objeto["voiceActivity"] as? [String: Any],
           let tipo = atividade["type"] as? String {
            // ACTIVITY_START não corta o playback aqui: quem manda é o
            // `interrupted` do servidor (evita corte por eco/ruído).
            if tipo == "ACTIVITY_END", estado == .ouvindo {
                estado = .pensando
            }
            return
        }

        if let conteudo = objeto["serverContent"] as? [String: Any] {
            tratarServerContent(conteudo)
        }
        // usageMetadata e campos futuros: ignorados de propósito.
    }

    private func tratarGoAway(timeLeft: String?) {
        // timeLeft é uma duração protobuf, ex.: "9.500s".
        var segundos = 10.0
        if let timeLeft, timeLeft.hasSuffix("s"),
           let valor = Double(timeLeft.dropLast()) {
            segundos = valor
        }
        // Se estiver no meio de uma resposta, usa o prazo para terminar o
        // turno; reconecta no turnComplete ou 2 s antes do limite.
        if estado == .ouvindo || segundos <= 3 {
            reconectarAgora()
            return
        }
        let espera = max(0.5, segundos - 2)
        tarefaGoAway?.cancel()
        tarefaGoAway = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(espera * 1_000_000_000))
            guard let self, self.ativo, !Task.isCancelled else { return }
            self.reconectarAgora()
        }
    }

    private func tratarServerContent(_ conteudo: [String: Any]) {
        if let parcial = (conteudo["interimInputTranscription"] as? [String: Any])?["text"] as? String,
           !parcial.isEmpty {
            if aguardandoNovaFala {
                falaEduardoFinal = ""
                aguardandoNovaFala = false
            }
            falaEduardoParcial = parcial
            if estado == .pensando { estado = .ouvindo }
        }

        if let final = (conteudo["inputTranscription"] as? [String: Any])?["text"] as? String,
           !final.isEmpty {
            if aguardandoNovaFala {
                falaEduardoFinal = ""
                aguardandoNovaFala = false
            }
            falaEduardoFinal += final
            falaEduardoParcial = ""
            if estado == .ouvindo { estado = .pensando }
        }

        if let saida = (conteudo["outputTranscription"] as? [String: Any])?["text"] as? String,
           !saida.isEmpty {
            falaOrbeParcial += saida
        }

        if (conteudo["interrupted"] as? NSNumber)?.boolValue == true {
            // Barge-in: corta a voz da Orbe na hora e limpa a fila.
            pararPlayback()
            fecharFalaOrbe()
            if estado == .falando || estado == .pensando {
                estado = .ouvindo
            }
        }

        if let turno = conteudo["modelTurn"] as? [String: Any],
           let partes = turno["parts"] as? [[String: Any]] {
            for parte in partes {
                guard let inline = parte["inlineData"] as? [String: Any],
                      let base64 = inline["data"] as? String,
                      let pcm = Data(base64Encoded: base64), !pcm.isEmpty else { continue }
                // mimeType esperado: audio/pcm;rate=24000
                agendarPlayback(pcm)
            }
        }

        if (conteudo["generationComplete"] as? NSNumber)?.boolValue == true {
            geracaoCompleta = true
            atualizarEstadoAposPlayback()
        }

        if (conteudo["turnComplete"] as? NSNumber)?.boolValue == true {
            turnoCompleto = true
            fecharFalaOrbe()
            aguardandoNovaFala = true
            if tarefaGoAway != nil {
                // goAway pendente e o turno fechou: troca de conexão agora.
                tarefaGoAway?.cancel()
                tarefaGoAway = nil
                reconectarAgora()
                return
            }
            atualizarEstadoAposPlayback()
        }
    }

    private func fecharFalaOrbe() {
        let texto = falaOrbeParcial.trimmingCharacters(in: .whitespacesAndNewlines)
        if !texto.isEmpty {
            falaOrbeFinal = texto
        }
        falaOrbeParcial = ""
    }

    private func atualizarEstadoAposPlayback() {
        guard ativo, setupPronto else { return }
        if buffersAgendados == 0, geracaoCompleta || turnoCompleto {
            if estado == .falando || estado == .pensando {
                estado = .ouvindo
            }
            geracaoCompleta = false
            turnoCompleto = false
            nivelSaida = 0
        }
    }

    // MARK: - Ferramentas

    private func tratarToolCall(_ toolCall: [String: Any], id: Int) {
        guard let chamadas = toolCall["functionCalls"] as? [[String: Any]], !chamadas.isEmpty else { return }
        if estado == .ouvindo || estado == .falando {
            estado = .pensando
        }
        let handler = config.toolHandler

        // Uma Task por chamada (paralelo), um único toolResponse no fim.
        var ordem: [(id: String, nome: String)] = []
        for chamada in chamadas {
            guard let nome = chamada["name"] as? String else { continue }
            let chamadaID = (chamada["id"] as? String) ?? UUID().uuidString
            let args = ((chamada["args"] as? [String: Any]) ?? [:])
                .mapValues { LiveJSONValue(any: $0) }
            ordem.append((chamadaID, nome))
            tarefasFerramentas[chamadaID] = Task {
                try await Self.executarFerramenta(handler: handler, nome: nome, args: args)
            }
        }
        guard !ordem.isEmpty else { return }

        Task { [weak self] in
            var respostas: [[String: Any]] = []
            for (chamadaID, nome) in ordem {
                guard let self else { return }
                let tarefa = self.tarefasFerramentas[chamadaID]
                let resposta: [String: Any]
                do {
                    let resultado: LiveJSONValue
                    if let tarefa {
                        resultado = try await tarefa.value
                    } else {
                        resultado = .nulo
                    }
                    resposta = ["result": resultado.foundationObject()]
                } catch is CancellationError {
                    // toolCallCancellation: não responde o que foi cancelado.
                    self.tarefasFerramentas[chamadaID] = nil
                    continue
                } catch {
                    resposta = ["error": Self.mensagemErroFerramenta(error)]
                }
                self.tarefasFerramentas[chamadaID] = nil
                respostas.append(["id": chamadaID, "name": nome, "response": resposta])
            }
            guard let self, self.ativo, id == self.conexaoID, !respostas.isEmpty,
                  let dados = self.jsonData(["toolResponse": ["functionResponses": respostas]]) else { return }
            self.filaEnvio?.yield(.outro(dados))
        }
    }

    /// Timeout de 20 s por ferramenta: o modelo não fica esperando para sempre.
    private nonisolated static func executarFerramenta(
        handler: @escaping @Sendable (String, [String: LiveJSONValue]) async throws -> LiveJSONValue,
        nome: String,
        args: [String: LiveJSONValue]
    ) async throws -> LiveJSONValue {
        try await withThrowingTaskGroup(of: LiveJSONValue.self) { grupo in
            grupo.addTask { try await handler(nome, args) }
            grupo.addTask {
                try await Task.sleep(nanoseconds: 20_000_000_000)
                throw LiveToolError.mensagem("A ferramenta demorou demais e foi cancelada.")
            }
            guard let primeiro = try await grupo.next() else {
                throw LiveToolError.mensagem("A ferramenta não devolveu resultado.")
            }
            grupo.cancelAll()
            return primeiro
        }
    }

    private nonisolated static func mensagemErroFerramenta(_ erro: Error) -> String {
        if let erroFerramenta = erro as? LiveToolError {
            switch erroFerramenta {
            case .ferramentaDesconhecida(let nome):
                return "Ferramenta desconhecida: \(nome)."
            case .mensagem(let mensagem):
                return mensagem
            }
        }
        return "A ferramenta falhou: \(erro.localizedDescription)"
    }

    // MARK: - Áudio: sessão, captura e playback

    private func pedirPermissaoMicrofone() async -> Bool {
        // AVAudioSession.requestRecordPermission está depreciado no iOS 17 em
        // favor de AVAudioApplication, mas continua funcionando; mantido aqui
        // por ser a API garantida. Migrar quando compilar no Mac (ver notas).
        await withCheckedContinuation { continuacao in
            AVAudioSession.sharedInstance().requestRecordPermission { permitido in
                continuacao.resume(returning: permitido)
            }
        }
    }

    private func prepararAudio() throws {
        let sessao = AVAudioSession.sharedInstance()
        // .voiceChat = cancelamento de eco do sistema (essencial para o mic
        // não ouvir a própria Orbe no alto-falante) + ducking de outros áudios.
        try sessao.setCategory(
            .playAndRecord,
            mode: config.voiceChatMode ? .voiceChat : .default,
            options: [.duckOthers, .defaultToSpeaker]
        )
        try sessao.setPreferredIOBufferDuration(0.02)
        try sessao.setActive(true)
        forcarAltoFalanteSePreciso()

        guard let formato = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Protocolo.taxaSaida,
            channels: 1,
            interleaved: false
        ) else {
            throw LiveToolError.mensagem("formato de áudio inválido")
        }
        formatoSaida = formato

        if !playerAnexado {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: formato)
            playerAnexado = true
        }
        if !engineRodando {
            engine.prepare()
            try engine.start()
            engineRodando = true
        }
        iniciarCaptura()
        iniciarDecaimentoNivelSaida()
    }

    /// Alto-falante por padrão, sem roubar de fone/Bluetooth conectado.
    private func forcarAltoFalanteSePreciso() {
        let sessao = AVAudioSession.sharedInstance()
        let temSaidaExterna = sessao.currentRoute.outputs.contains { saida in
            saida.portType == .headphones
                || saida.portType == .bluetoothA2DP
                || saida.portType == .bluetoothHFP
                || saida.portType == .bluetoothLE
                || saida.portType == .carAudio
        }
        if !temSaidaExterna {
            try? sessao.overrideOutputAudioPort(.speaker)
        }
    }

    private func iniciarCaptura() {
        guard captura == nil else { return }
        let entrada = engine.inputNode
        let formatoEntrada = entrada.outputFormat(forBus: 0)
        guard formatoEntrada.sampleRate > 0,
              let captura = CapturaMicrofone(formatoEntrada: formatoEntrada) else { return }
        self.captura = captura
        // Buffer de 4096 frames (~85 ms a 48 kHz): equilíbrio latência/calor.
        entrada.installTap(onBus: 0, bufferSize: 4_096, format: formatoEntrada) { [weak self, captura] buffer, _ in
            guard let (pcm, nivel) = captura.converter(buffer) else { return }
            Task { @MainActor [weak self] in
                self?.receberAudioCapturado(pcm, nivel: nivel)
            }
        }
    }

    private func receberAudioCapturado(_ pcm: Data, nivel: Float) {
        guard ativo else { return }
        // Suaviza para o orbe não tremer a cada chunk.
        nivelEntrada = max(nivel, nivelEntrada * 0.6)
        acumuladorPCM.append(pcm)
        while acumuladorPCM.count >= Protocolo.bytesPorChunk {
            let chunk = acumuladorPCM.prefix(Protocolo.bytesPorChunk)
            acumuladorPCM.removeFirst(Protocolo.bytesPorChunk)
            enviarChunkAudio(Data(chunk))
        }
    }

    private func enviarChunkAudio(_ pcm: Data) {
        guard ativo else { return }
        guard setupPronto else {
            // Enquanto (re)conecta, guarda até ~2 s para não perder o começo
            // da frase; mais que isso, descarta o mais velho.
            audioBufferizado.append(pcm)
            if audioBufferizado.count > 20 {
                audioBufferizado.removeFirst(audioBufferizado.count - 20)
            }
            return
        }
        // Congestionamento: se a rede travar, descarta áudio velho em vez de
        // acumular atraso (conversa ao vivo não pode ficar "atrasada").
        guard chunksAudioPendentes < 30 else { return }
        let mensagem: [String: Any] = [
            "realtimeInput": [
                "audio": [
                    "data": pcm.base64EncodedString(),
                    "mimeType": Protocolo.mimeAudioEntrada,
                ],
            ],
        ]
        guard let dados = jsonData(mensagem) else { return }
        chunksAudioPendentes += 1
        filaEnvio?.yield(.audio(dados))
    }

    /// Agenda um chunk PCM16 24 kHz no player. Buffers agendados em sequência
    /// tocam sem gap; o completion (.dataPlayedBack) marca o fim real.
    private func agendarPlayback(_ pcm: Data) {
        guard let formato = formatoSaida, engineRodando else { return }
        let amostras = pcm.count / 2
        guard amostras > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: formato, frameCapacity: AVAudioFrameCount(amostras)),
              let canal = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(amostras)

        var somaQuadrados: Double = 0
        pcm.withUnsafeBytes { bruto in
            let int16 = bruto.bindMemory(to: Int16.self)
            for i in 0..<amostras {
                let valor = Float(int16[i]) / 32_768.0
                canal[i] = valor
                somaQuadrados += Double(valor * valor)
            }
        }
        let rms = Float(sqrt(somaQuadrados / Double(amostras)))
        nivelSaida = max(min(1, rms * 2.5), nivelSaida * 0.7)

        geracaoCompleta = false
        turnoCompleto = false
        if estado == .ouvindo || estado == .pensando {
            estado = .falando
        }
        buffersAgendados += 1
        let geracao = geracaoPlayback
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, geracao == self.geracaoPlayback else { return }
                self.buffersAgendados = max(0, self.buffersAgendados - 1)
                self.atualizarEstadoAposPlayback()
            }
        }
        if !player.isPlaying {
            player.play()
        }
    }

    /// Barge-in/parada: corta o som agora e descarta tudo que estava na fila.
    private func pararPlayback() {
        geracaoPlayback += 1
        buffersAgendados = 0
        if player.isPlaying {
            player.stop()
        }
        nivelSaida = 0
    }

    private func pararAudio() {
        tarefaNivelSaida?.cancel()
        tarefaNivelSaida = nil
        if captura != nil {
            engine.inputNode.removeTap(onBus: 0)
            captura = nil
        }
        acumuladorPCM.removeAll()
        pararPlayback()
        if engineRodando {
            engine.stop()
            engineRodando = false
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    /// O nível de saída é medido ao agendar o chunk; o decaimento evita o
    /// orbe ficar "aceso" parado entre chunks. 10x/s é barato.
    private func iniciarDecaimentoNivelSaida() {
        tarefaNivelSaida?.cancel()
        tarefaNivelSaida = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.estado != .falando {
                    if self.nivelSaida > 0 { self.nivelSaida = 0 }
                } else {
                    self.nivelSaida *= 0.82
                }
                if self.nivelEntrada > 0, self.estado != .ouvindo {
                    self.nivelEntrada *= 0.7
                }
            }
        }
    }

    private func observarInterrupcoesDeAudio() {
        let centro = NotificationCenter.default
        // Tokens descartados de propósito: os blocos capturam [weak self] e
        // viram no-op após o deinit, sem ciclo de retenção.
        _ = centro.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] notificacao in
            guard let tipoValor = notificacao.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let tipo = AVAudioSession.InterruptionType(rawValue: tipoValor) else { return }
            let opcoesValor = notificacao.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let deveRetomar = AVAudioSession.InterruptionOptions(rawValue: opcoesValor).contains(.shouldResume)
            Task { @MainActor [weak self] in
                guard let self, self.ativo else { return }
                switch tipo {
                case .began:
                    // Ligação etc.: para de tocar; o socket segue e o VAD
                    // do servidor lida com o silêncio. Se passar de ~120 s
                    // sem entrada, o servidor fecha e reconectamos.
                    self.pararPlayback()
                    if self.estado == .falando { self.estado = .ouvindo }
                case .ended:
                    if deveRetomar, !self.engineRodando {
                        try? self.prepararAudio()
                    }
                @unknown default:
                    break
                }
            }
        }
        _ = centro.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            // Troca de rota pode parar o engine e mudar o formato de entrada:
            // reinstala o tap com o formato novo e religa o engine.
            Task { @MainActor [weak self] in
                guard let self, self.ativo else { return }
                if self.captura != nil {
                    self.engine.inputNode.removeTap(onBus: 0)
                    self.captura = nil
                }
                if !self.engine.isRunning {
                    try? self.engine.start()
                    self.engineRodando = self.engine.isRunning
                }
                self.iniciarCaptura()
                self.forcarAltoFalanteSePreciso()
            }
        }
        _ = centro.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.ativo else { return }
                self.forcarAltoFalanteSePreciso()
            }
        }
    }
}

// MARK: - Captura do microfone (fora da MainActor)

/// Converte o áudio do tap (formato do aparelho, ex.: 48 kHz float) para
/// PCM16 mono 16 kHz. Vive fora da MainActor porque o tap roda na fila de
/// áudio; só o tap usa esta instância, por isso @unchecked Sendable é seguro.
private final class CapturaMicrofone: @unchecked Sendable {
    private let conversor: AVAudioConverter
    private let formatoDestino: AVAudioFormat
    private let taxaOrigem: Double

    init?(formatoEntrada: AVAudioFormat) {
        guard let destino = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ), let conversor = AVAudioConverter(from: formatoEntrada, to: destino) else {
            return nil
        }
        self.formatoDestino = destino
        self.conversor = conversor
        self.taxaOrigem = formatoEntrada.sampleRate
    }

    /// Devolve (PCM16 16 kHz, nível RMS 0–1) ou nil se não houver áudio útil.
    func converter(_ entrada: AVAudioPCMBuffer) -> (Data, Float)? {
        guard entrada.frameLength > 0 else { return nil }
        let capacidade = AVAudioFrameCount(Double(entrada.frameLength) * 16_000 / taxaOrigem) + 1_024
        guard let saida = AVAudioPCMBuffer(pcmFormat: formatoDestino, frameCapacity: capacidade) else {
            return nil
        }
        var erro: NSError?
        var entregou = false
        let status = conversor.convert(to: saida, error: &erro) { _, statusSaida in
            if entregou {
                statusSaida.pointee = .noDataNow
                return nil
            }
            entregou = true
            statusSaida.pointee = .haveData
            return entrada
        }
        guard status != .error, erro == nil, saida.frameLength > 0,
              let canal = saida.int16ChannelData?[0] else {
            return nil
        }
        let amostras = Int(saida.frameLength)
        var somaQuadrados: Double = 0
        for i in 0..<amostras {
            let valor = Double(canal[i]) / 32_768.0
            somaQuadrados += valor * valor
        }
        let rms = Float(sqrt(somaQuadrados / Double(amostras)))
        let nivel = min(1, rms * 3)
        let dados = Data(bytes: UnsafeRawPointer(canal), count: amostras * 2)
        return (dados, nivel)
    }
}
