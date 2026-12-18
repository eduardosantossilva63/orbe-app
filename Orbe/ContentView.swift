import SwiftUI
import AVFoundation

// Corpo da Orbe no iPhone: chat por texto e voz, com histórico salvo.
// O cérebro (persona, memória, modelo) fica no backend — por isso o
// aparelho portátil futuro reaproveita tudo, só trocando o corpo.

struct Message: Identifiable, Codable, Equatable {
    var id = UUID()
    let role: String // "user" ou "assistant"
    let text: String
}

@MainActor
final class ChatViewModel: ObservableObject {
    @Published var messages: [Message] = [] { didSet { save() } }
    @Published var input = ""
    @Published var loading = false
    @Published var connectionStatus = ""

    @AppStorage("backendURL") var backendURL = ""
    @AppStorage("backendToken") var backendToken = ""
    @AppStorage("speakReplies") var speakReplies = true

    private let synthesizer = AVSpeechSynthesizer()
    private let storageKey = "orbe.messages.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode([Message].self, from: data) {
            messages = saved
        }
    }

    private func save() {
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
            let reply = try await askBackend(text)
            messages.append(Message(role: "assistant", text: reply))
            if speakReplies { speak(reply) }
        } catch {
            messages.append(Message(
                role: "assistant",
                text: "Não consegui falar com meu cérebro agora, Eduardo. Confere o endereço do servidor nas configurações (engrenagem) e tenta de novo."
            ))
        }
    }

    func testConnection() async {
        connectionStatus = "Testando…"
        guard let base = normalizedBaseURL(),
              let url = URL(string: base + "/health") else {
            connectionStatus = "Endereço inválido ou vazio."
            return
        }
        do {
            let (_, response) = try await URLSession.shared.data(from: url)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            connectionStatus = code == 200
                ? "Cérebro online ✅"
                : "Servidor respondeu com código \(code)."
        } catch {
            connectionStatus = "Sem resposta do servidor."
        }
    }

    private func normalizedBaseURL() -> String? {
        var base = backendURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        return base.isEmpty ? nil : base
    }

    private func askBackend(_ text: String) async throws -> String {
        guard let base = normalizedBaseURL(),
              let url = URL(string: base + "/chat") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !backendToken.isEmpty {
            request.setValue("Bearer \(backendToken)", forHTTPHeaderField: "Authorization")
        }
        let history = messages.dropLast().suffix(20).map {
            ["role": $0.role, "content": $0.text]
        }
        request.httpBody = try JSONSerialization.data(
            withJSONObject: ["message": text, "history": history]
        )
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return json?["reply"] as? String ?? "Resposta vazia do servidor."
    }

    private func speak(_ text: String) {
        stopSpeaking()
        // Fala mesmo com o iPhone no silencioso.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "pt-BR")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    func testVoice() {
        speak("Oi, Eduardo. Sou a Orbe, e agora você está ouvindo minha voz.")
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}

struct ContentView: View {
    @StateObject private var vm = ChatViewModel()
    @StateObject private var speech = SpeechRecognizer()
    @State private var showSettings = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if vm.messages.isEmpty {
                    emptyState
                } else {
                    messageList
                }
                inputBar
            }
            .background(Color(red: 0.04, green: 0.03, blue: 0.09).ignoresSafeArea())
            .navigationTitle("Orbe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        vm.stopSpeaking()
                    } label: {
                        Image(systemName: "speaker.slash")
                    }
                    .foregroundStyle(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                    .foregroundStyle(.white)
                }
            }
            .sheet(isPresented: $showSettings) { settings }
        }
        .preferredColorScheme(.dark)
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Spacer()
            Circle()
                .fill(
                    RadialGradient(
                        colors: [.purple, .indigo, .black],
                        center: UnitPoint(x: 0.38, y: 0.34),
                        startRadius: 8,
                        endRadius: 110
                    )
                )
                .frame(width: 150, height: 150)
                .shadow(color: .purple.opacity(0.55), radius: 28)
            Text("Fala, Eduardo!")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("Aperta o microfone e manda a braba,\nou escreve aqui embaixo.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.65))
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(vm.messages) { msg in
                        HStack {
                            if msg.role == "user" { Spacer(minLength: 48) }
                            Text(msg.text)
                                .foregroundStyle(.white)
                                .padding(11)
                                .background(
                                    msg.role == "user"
                                        ? Color.purple.opacity(0.75)
                                        : Color.white.opacity(0.12)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                            if msg.role != "user" { Spacer(minLength: 48) }
                        }
                        .id(msg.id)
                    }
                    if vm.loading {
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
            .onChange(of: vm.messages.count) {
                if let last = vm.messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            Button {
                speech.toggle { transcript in
                    vm.input = transcript
                    Task { await vm.send() }
                }
            } label: {
                Image(systemName: speech.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(speech.isRecording ? .red : .purple)
            }

            TextField("Fala com a Orbe…", text: $vm.input)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await vm.send() } }

            Button {
                Task { await vm.send() }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 34))
            }
            .disabled(vm.loading || vm.input.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding()
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Section("Cérebro (servidor)") {
                    TextField("Endereço do servidor (https://…)", text: $vm.backendURL)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                    SecureField("Token de acesso", text: $vm.backendToken)
                    Button("Testar conexão") {
                        Task { await vm.testConnection() }
                    }
                    if !vm.connectionStatus.isEmpty {
                        Text(vm.connectionStatus)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Voz") {
                    Toggle("Responder falando", isOn: $vm.speakReplies)
                    Button("Testar voz") {
                        vm.testVoice()
                    }
                }
                Section {
                    Button("Apagar conversa", role: .destructive) {
                        vm.clearConversation()
                    }
                }
            }
            .navigationTitle("Configurações")
            .toolbar {
                Button("Pronto") { showSettings = false }
            }
        }
    }
}
