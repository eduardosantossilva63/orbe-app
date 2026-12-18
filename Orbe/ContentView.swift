import SwiftUI
import AVFoundation

// Orbe v2 — o Jarvis de Windows em português, adaptado para o iPhone:
// conversa por voz em tempo real (Gemini Live), visuais animados, vozes,
// ferramentas com permissões e configuração guiada. O modo texto/voz nativa
// da v1 continua como reserva. A chave do Gemini nunca entra no app.

struct Message: Identifiable, Codable, Equatable {
    var id = UUID()
    let role: String
    let text: String
}

@MainActor
final class AppModel: ObservableObject {
    @Published var messages: [Message] = [] { didSet { saveMessages() } }
    @Published var input = ""
    @Published var loading = false
    @Published var connectionStatus = ""

    // Mesmas chaves da v1: atualizar por cima não perde nada.
    @AppStorage("backendURL") var backendURL = ""
    @AppStorage("backendToken") var backendToken = ""
    @AppStorage("speakReplies") var speakReplies = true
    @AppStorage("orbe.voiceName") var voiceName = OrbeVoices.padrao
    @AppStorage("orbe.visual") var visualRaw = OrbVisualKind.orbe.rawValue
    @AppStorage("orbe.comoChamar") var comoChamar = "Eduardo"
    @AppStorage("orbe.onboardedV2") var onboardedV2 = false

    private let synthesizer = AVSpeechSynthesizer()
    private let storageKey = "orbe.messages.v1"

    var visual: OrbVisualKind { OrbVisualKind(rawValue: visualRaw) ?? .orbe }
    var brain: BrainClient { BrainClient(baseURL: backendURL, token: backendToken) }
    var nomeChamada: String { comoChamar.isEmpty ? "Eduardo" : comoChamar }

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([Message].self, from: data) {
            messages = saved
        }
    }

    private func saveMessages() {
        let trimmed = Array(messages.suffix(200))
        if let data = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    func clearConversation() {
        messages = []
        stopSpeaking()
    }

    func send() async {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !loading else { return }
        input = ""
        messages.append(Message(role: "user", text: text))
        loading = true
        defer { loading = false }
        do {
            let history = messages.dropLast().suffix(20).map {
                ["role": $0.role, "content": $0.text]
            }
            let reply = try await brain.chat(message: text, history: history)
            messages.append(Message(role: "assistant", text: reply))
            if speakReplies { speak(reply) }
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription
                ?? "Não consegui falar com meu cérebro agora, \(nomeChamada)."
            messages.append(Message(role: "assistant", text: msg))
        }
    }

    func testConnection() async {
        connectionStatus = "Testando…"
        do {
            let health = try await brain.health()
            let versao = health["version"] as? NSNumber
            connectionStatus = versao?.intValue == 2
                ? "Cérebro online, versão 2 ✅ Conversa ao vivo liberada."
                : "Cérebro online ✅ (versão antiga; cola o Worker v2 para liberar a conversa ao vivo)"
        } catch {
            connectionStatus = (error as? LocalizedError)?.errorDescription
                ?? "Sem resposta do servidor."
        }
    }

    func speak(_ text: String, tomAgudo: Float = 1.0, velocidade: Float = 0.5) {
        stopSpeaking()
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "pt-BR")
        utterance.rate = velocidade
        utterance.pitchMultiplier = tomAgudo
        synthesizer.speak(utterance)
    }

    func testVoice() {
        speak("Oi, \(nomeChamada). Sou a Orbe, e agora você está ouvindo minha voz.")
    }

    func previewVoice(_ voz: OrbeVoice) {
        speak("Oi, sou a Orbe. Na conversa ao vivo, minha voz é a \(voz.apelido.lowercased()): \(voz.descricao.lowercased()).",
              tomAgudo: voz.tomAgudo, velocidade: voz.velocidade)
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}

struct ContentView: View {
    @StateObject private var model = AppModel()
    @StateObject private var tools = ToolCenter()
    @StateObject private var speech = SpeechRecognizer()
    @State private var aba = 0
    @State private var showSettings = false
    @State private var live: LiveSession?
    @State private var manualPhotoPicker = false
    @State private var manualCamera = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $aba) {
            liveTab
                .tabItem { Label("Conversa", systemImage: "waveform.circle.fill") }
                .tag(0)
            textTab
                .tabItem { Label("Texto", systemImage: "text.bubble") }
                .tag(1)
            NavigationStack { NotesView(tools: tools) }
                .tabItem { Label("Anotações", systemImage: "note.text") }
                .tag(2)
            NavigationStack { RemindersView(tools: tools) }
                .tabItem { Label("Lembretes", systemImage: "bell.badge") }
                .tag(3)
        }
        .preferredColorScheme(.dark)
        .tint(.purple)
        .sheet(isPresented: $showSettings) {
            OrbeSettingsView(model: model, tools: tools)
        }
        .sheet(isPresented: Binding(
            get: { !model.onboardedV2 },
            set: { if !$0 { model.onboardedV2 = true } }
        )) {
            OnboardingView(model: model, tools: tools)
        }
        .sheet(isPresented: $tools.showPhotoPicker) {
            PhotoPicker { dados in tools.fotoEscolhida(dados) }
        }
        .sheet(isPresented: $manualPhotoPicker) {
            PhotoPicker { dados in
                manualPhotoPicker = false
                if let dados {
                    live?.sendImage(dados, pergunta: "Olha isso para mim e me explica o que é. Se parecer golpe, avisa.")
                }
            }
        }
        .sheet(isPresented: $manualCamera) {
            CameraPicker { dados in
                manualCamera = false
                if let dados {
                    live?.sendImage(dados, pergunta: "Olha isso para mim e me explica o que é. Se parecer golpe, avisa.")
                }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $tools.showDocumentPicker) {
            DocumentPicker { url in tools.documentoEscolhido(url: url) }
        }
        .sheet(item: $tools.mailDraft) { draft in
            if MailComposer.disponivel {
                MailComposer(draft: draft) { tools.mailDraft = nil }
                    .ignoresSafeArea()
            } else {
                VStack(spacing: 14) {
                    Text("E-mail pronto").font(.headline)
                    Text("Nenhuma conta configurada no app Mail. O texto está aqui para copiar:")
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text("\(draft.assunto)\n\n\(draft.corpo)")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    Button("Fechar") { tools.mailDraft = nil }
                }
                .padding()
            }
        }
        .sheet(isPresented: Binding(
            get: { tools.shareItems != nil },
            set: { if !$0 { tools.shareItems = nil } }
        )) {
            if let items = tools.shareItems {
                ShareSheet(items: items) { tools.shareItems = nil }
            }
        }
        .alert(item: $tools.pendingConfirmation) { confirmacao in
            Alert(
                title: Text(confirmacao.titulo),
                message: Text(confirmacao.mensagem),
                primaryButton: .destructive(Text("Sim")) {
                    tools.responderConfirmacao(true)
                },
                secondaryButton: .cancel(Text("Não")) {
                    tools.responderConfirmacao(false)
                }
            )
        }
        .onAppear { sincronizarCerebro() }
        .onChange(of: model.backendURL) { sincronizarCerebro() }
        .onChange(of: model.backendToken) { sincronizarCerebro() }
        .onChange(of: scenePhase) { _, fase in
            if fase == .background {
                live?.suspenderParaBackground()
            }
        }
    }

    private func sincronizarCerebro() {
        tools.brain = model.brain
    }

    // MARK: Conversa ao vivo

    private var liveTab: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.04, green: 0.03, blue: 0.09).ignoresSafeArea()
                if let live {
                    LiveConversationView(
                        session: live, model: model,
                        onStop: {
                            live.stop()
                            self.live = nil
                        },
                        onPhoto: { manualPhotoPicker = true },
                        onCamera: { manualCamera = true },
                        onFallback: { aba = 1 }
                    )
                } else {
                    idleLiveView
                }
            }
            .navigationTitle("Orbe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .foregroundStyle(.white)
                    .accessibilityLabel("Configurações")
                }
            }
        }
    }

    private var idleLiveView: some View {
        VStack(spacing: 18) {
            Spacer()
            OrbVisualView(kind: model.visual, mood: .ocioso, level: 0.15)
                .frame(width: 260, height: 260)
            Text("Fala, \(model.nomeChamada)!")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("Conversa por voz em tempo real.\nVocê pode me interromper falando por cima.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.65))
            Button {
                iniciarConversa()
            } label: {
                Label("Conversar com a Orbe", systemImage: "mic.fill")
                    .font(.headline)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 13)
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            if !model.brain.configurado {
                Text("Falta configurar o endereço do cérebro e o token na engrenagem.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }
            Spacer()
        }
        .padding()
    }

    private func iniciarConversa() {
        model.stopSpeaking()
        sincronizarCerebro()
        let brain = model.brain
        let voice = model.voiceName
        let toolsRef = tools
        let permissoes = OrbePermission.allCases
            .filter { tools.permitido($0) }
            .map(\.rawValue)
        let comoChamar = model.comoChamar

        Task {
            let fatos = tools.permitido(.memoria) ? await brain.memoria() : []
            let persona = OrbePersona.systemInstruction(
                comoChamar: comoChamar, fatos: fatos,
                permissoesLigadas: permissoes)
            let declaracoes = ToolCenter.declarations()
            let config = LiveConfig(
                tokenProvider: { resumeHandle in
                    let resposta = try await brain.liveToken(
                        voice: voice, systemInstruction: persona,
                        tools: declaracoes, resumeHandle: resumeHandle)
                    let expira = resposta.expiresAt.flatMap {
                        ISO8601DateFormatter().date(from: $0)
                    }
                    return LiveToken(token: resposta.token, expiresAt: expira,
                                     model: resposta.model, wsUrl: resposta.wsUrl)
                },
                systemInstruction: persona,
                voiceName: voice,
                languageCode: "pt-BR",
                functionDeclarations: declaracoes
                    .map { LiveJSONValue(any: $0) },
                toolHandler: { nome, args in
                    let argumentos = args.mapValues { $0.foundationObject() }
                    let resultado = await toolsRef.execute(name: nome, args: argumentos)
                    return LiveJSONValue(any: resultado)
                }
            )
            let sessao = LiveSession(config: config)
            tools.onPhotoChosen = { dados in
                sessao.sendImage(dados, pergunta: "Olha isso para mim e me explica o que é. Se parecer golpe, avisa.")
            }
            live = sessao
            sessao.start()
        }
    }

    // MARK: Texto (reserva)

    private var textTab: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.messages.isEmpty {
                    VStack(spacing: 16) {
                        Spacer()
                        OrbVisualView(kind: model.visual, mood: .ocioso, level: 0.1)
                            .frame(width: 170, height: 170)
                        Text("Modo texto")
                            .font(.title3.bold())
                            .foregroundStyle(.white)
                        Text("Reserva para quando a conversa ao vivo falhar ou a cota gratuita acabar.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.horizontal)
                        Spacer()
                    }
                } else {
                    messageList
                }
                inputBar
            }
            .background(Color(red: 0.04, green: 0.03, blue: 0.09).ignoresSafeArea())
            .navigationTitle("Orbe · Texto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.stopSpeaking() } label: {
                        Image(systemName: "speaker.slash")
                    }
                    .foregroundStyle(.white)
                    .accessibilityLabel("Parar de falar")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .foregroundStyle(.white)
                    .accessibilityLabel("Configurações")
                }
            }
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(model.messages) { msg in
                        HStack {
                            if msg.role == "user" { Spacer(minLength: 48) }
                            Text(msg.text)
                                .foregroundStyle(.white)
                                .padding(11)
                                .background(msg.role == "user"
                                    ? Color.purple.opacity(0.75)
                                    : Color.white.opacity(0.12))
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                            if msg.role != "user" { Spacer(minLength: 48) }
                        }
                        .id(msg.id)
                    }
                    if model.loading {
                        HStack {
                            ProgressView().tint(.white)
                            Text("Orbe pensando…")
                                .foregroundStyle(.white.opacity(0.6))
                            Spacer()
                        }
                    }
                }
                .padding()
            }
            .onChange(of: model.messages.count) {
                if let last = model.messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            Button {
                speech.toggle { transcript in
                    model.input = transcript
                    Task { await model.send() }
                }
            } label: {
                Image(systemName: speech.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(speech.isRecording ? .red : .purple)
            }
            .accessibilityLabel(speech.isRecording ? "Parar de ouvir" : "Falar com a Orbe")

            TextField("Fala com a Orbe…", text: $model.input)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await model.send() } }

            Button {
                Task { await model.send() }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 34))
            }
            .disabled(model.loading
                      || model.input.trimmingCharacters(in: .whitespaces).isEmpty)
            .accessibilityLabel("Enviar")
        }
        .padding()
    }
}

struct LiveConversationView: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var model: AppModel
    var onStop: () -> Void
    var onPhoto: () -> Void
    var onCamera: () -> Void
    var onFallback: () -> Void
    @State private var textoRapido = ""

    private var mood: OrbMood {
        switch session.estado {
        case .ocioso: return .ocioso
        case .conectando, .reconectando: return .conectando
        case .ouvindo: return .ouvindo
        case .pensando: return .pensando
        case .falando: return .falando
        case .erro: return .erro
        }
    }

    private var nivel: Double {
        switch session.estado {
        case .falando: return Double(session.nivelSaida)
        case .ouvindo: return Double(session.nivelEntrada)
        default: return 0.12
        }
    }

    private var statusTexto: String {
        switch session.estado {
        case .ocioso: return "Pronta"
        case .conectando: return "Conectando com meu cérebro…"
        case .reconectando: return "Reconectando…"
        case .ouvindo: return "Ouvindo você — pode falar"
        case .pensando: return "Pensando…"
        case .falando: return "Falando — pode me interromper"
        case .erro(let msg): return msg
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            OrbVisualView(kind: model.visual, mood: mood, level: nivel)
                .frame(width: 250, height: 250)
                .padding(.top, 8)

            Text(statusTexto)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(mood == .erro ? .red : .white.opacity(0.8))
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            transcript.frame(maxHeight: .infinity)

            if case .erro = session.estado {
                Button("Ir para o modo texto") { onFallback() }
                    .buttonStyle(.bordered)
                    .tint(.purple)
            }

            HStack(spacing: 12) {
                TextField("Escrever para a Orbe…", text: $textoRapido)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { enviarTexto() }
                Button { enviarTexto() } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                }
                .disabled(textoRapido.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityLabel("Enviar texto")
            }
            .padding(.horizontal)

            HStack(spacing: 26) {
                Button(action: onPhoto) {
                    VStack(spacing: 4) {
                        Image(systemName: "photo.on.rectangle").font(.title2)
                        Text("Mostrar foto").font(.caption)
                    }
                }
                .foregroundStyle(.white.opacity(0.85))

                Button(action: onCamera) {
                    VStack(spacing: 4) {
                        Image(systemName: "camera").font(.title2)
                        Text("Câmera").font(.caption)
                    }
                }
                .foregroundStyle(.white.opacity(0.85))

                Button(role: .destructive, action: onStop) {
                    VStack(spacing: 4) {
                        Image(systemName: "phone.down.fill").font(.title2)
                        Text("Encerrar").font(.caption)
                    }
                }
                .foregroundStyle(.red)
            }
            .padding(.bottom, 10)
        }
    }

    private func enviarTexto() {
        let texto = textoRapido.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !texto.isEmpty else { return }
        textoRapido = ""
        session.sendText(texto)
    }

    private var transcript: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                let falaEduardo = session.falaEduardoParcial.isEmpty
                    ? session.falaEduardoFinal : session.falaEduardoParcial
                let falaOrbe = session.falaOrbeParcial.isEmpty
                    ? session.falaOrbeFinal : session.falaOrbeParcial
                if !falaEduardo.isEmpty { bubble(texto: falaEduardo, meu: true) }
                if !falaOrbe.isEmpty { bubble(texto: falaOrbe, meu: false) }
                if falaEduardo.isEmpty && falaOrbe.isEmpty {
                    Text("A transcrição aparece aqui enquanto vocês conversam.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(.horizontal)
        }
    }

    private func bubble(texto: String, meu: Bool) -> some View {
        HStack {
            if meu { Spacer(minLength: 44) }
            Text(texto)
                .foregroundStyle(.white)
                .padding(11)
                .background(meu ? Color.purple.opacity(0.75) : Color.white.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 16))
            if !meu { Spacer(minLength: 44) }
        }
    }
}
