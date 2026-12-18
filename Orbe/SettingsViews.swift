import SwiftUI
import AVFoundation

// Configurações completas (engrenagem) e assistente de primeira abertura,
// no espírito do Jarvis de Windows: 6 passos, permissões desligadas por
// padrão e tudo mudável depois sem editar arquivo nenhum.

struct PermissionsView: View {
    @ObservedObject var tools: ToolCenter

    var body: some View {
        Form {
            Section {
                Text("Você decide o que a Orbe pode fazer. Tudo começa desligado, igual ao Jarvis. Ações sensíveis, como apagar uma anotação, pedem confirmação na tela.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Permissões") {
                ForEach(OrbePermission.allCases) { permissao in
                    Toggle(isOn: Binding(
                        get: { tools.permitido(permissao) },
                        set: { tools.definir(permissao, $0) }
                    )) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(permissao.rawValue)
                                Text(permissao.detalhe)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: permissao.simbolo)
                        }
                    }
                }
            }
        }
        .navigationTitle("Permissões")
    }
}

struct VoicePickerView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Text("A prévia usa a voz do iPhone só para dar uma ideia do tom. Na conversa ao vivo, quem fala é a voz do Google que você escolher aqui.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Section("Vozes da Orbe") {
                ForEach(OrbeVoices.todas) { voz in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(voz.apelido)
                            Text("\(voz.descricao) · \(voz.nomeGoogle)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            model.previewVoice(voz)
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Ouvir prévia da voz \(voz.apelido)")
                        if model.voiceName == voz.nomeGoogle {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.purple)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.voiceName = voz.nomeGoogle }
                }
            }
        }
        .navigationTitle("Voz")
    }
}

struct VisualPickerView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                OrbVisualView(kind: model.visual, mood: .ouvindo, level: 0.45)
                    .frame(height: 220)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.black.opacity(0.35))
            }
            Section("Visuais") {
                ForEach(OrbVisualKind.allCases) { visual in
                    HStack {
                        Label(visual.rawValue, systemImage: visual.simbolo)
                        Spacer()
                        if model.visual == visual {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.purple)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.visualRaw = visual.rawValue }
                }
            }
        }
        .navigationTitle("Visual")
    }
}

struct NotesView: View {
    @ObservedObject var tools: ToolCenter
    @State private var nova = ""

    var body: some View {
        Form {
            Section("Nova anotação") {
                HStack {
                    TextField("Anota aí…", text: $nova)
                    Button("Guardar") {
                        let texto = nova.trimmingCharacters(in: .whitespaces)
                        guard !texto.isEmpty else { return }
                        tools.notes.insert(OrbeNote(texto: texto), at: 0)
                        nova = ""
                    }
                    .disabled(nova.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("Anotações") {
                if tools.notes.isEmpty {
                    Text("Nada por aqui ainda. Fala \"Orbe, anota aí…\" na conversa ao vivo.")
                        .foregroundStyle(.secondary)
                }
                ForEach(tools.notes) { nota in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(nota.texto)
                        Text(nota.criadaEm, style: .date)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete { indices in
                    tools.notes.remove(atOffsets: indices)
                }
            }
        }
        .navigationTitle("Anotações")
    }
}

struct RemindersView: View {
    @ObservedObject var tools: ToolCenter

    var body: some View {
        Form {
            Section("Próximos") {
                let futuros = tools.reminders.filter { $0.disparaEm > Date() }
                if futuros.isEmpty {
                    Text("Nenhum lembrete. Fala \"Orbe, me lembra em 20 minutos…\".")
                        .foregroundStyle(.secondary)
                }
                ForEach(futuros) { lembrete in
                    HStack {
                        Image(systemName: lembrete.ehTimer ? "timer" : "bell")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lembrete.texto)
                            Text(lembrete.disparaEm, style: .relative)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { indices in
                    for i in indices { tools.apagarLembrete(futuros[i]) }
                }
            }
        }
        .navigationTitle("Lembretes")
    }
}

struct OrbeSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var tools: ToolCenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Cérebro (servidor)") {
                    TextField("Endereço do servidor (https://…)", text: $model.backendURL)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    SecureField("Token de acesso", text: $model.backendToken)
                    Button("Testar conexão") {
                        Task { await model.testConnection() }
                    }
                    if !model.connectionStatus.isEmpty {
                        Text(model.connectionStatus)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Orbe") {
                    HStack {
                        Text("Como ela te chama")
                        Spacer()
                        TextField("Eduardo", text: $model.comoChamar)
                            .multilineTextAlignment(.trailing)
                            .frame(maxWidth: 160)
                    }
                    NavigationLink {
                        VoicePickerView(model: model)
                    } label: {
                        Label("Voz: \(OrbeVoices.buscar(model.voiceName).apelido)",
                              systemImage: "waveform")
                    }
                    NavigationLink {
                        VisualPickerView(model: model)
                    } label: {
                        Label("Visual: \(model.visual.rawValue)",
                              systemImage: model.visual.simbolo)
                    }
                    Toggle("Responder falando no modo texto", isOn: $model.speakReplies)
                    Button("Testar voz do iPhone") { model.testVoice() }
                }

                Section("Mãos da Orbe") {
                    NavigationLink {
                        PermissionsView(tools: tools)
                    } label: {
                        Label("Permissões", systemImage: "hand.raised")
                    }
                    NavigationLink {
                        NotesView(tools: tools)
                    } label: {
                        Label("Anotações (\(tools.notes.count))", systemImage: "note.text")
                    }
                    NavigationLink {
                        RemindersView(tools: tools)
                    } label: {
                        Label("Lembretes", systemImage: "bell.badge")
                    }
                }

                Section("Privacidade") {
                    Text("A chave do Gemini fica só no servidor, nunca no app. No plano gratuito do Google, o conteúdo das conversas pode ser usado para melhorar os produtos deles — não fale senhas nem dados sensíveis com a Orbe.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button("Refazer configuração guiada") {
                        model.onboardedV2 = false
                        dismiss()
                    }
                    Button("Apagar conversa de texto", role: .destructive) {
                        model.clearConversation()
                    }
                }
            }
            .navigationTitle("Configurações")
            .toolbar {
                Button("Pronto") { dismiss() }
            }
        }
    }
}

// MARK: - Assistente de primeira abertura (6 passos)

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var tools: ToolCenter
    @State private var passo = 0
    @State private var micStatus = ""

    private let totalPassos = 6

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                ProgressView(value: Double(passo + 1), total: Double(totalPassos))
                    .tint(.purple)
                    .padding(.horizontal)

                ScrollView {
                    conteudo
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack {
                    if passo > 0 {
                        Button("Voltar") { passo -= 1 }
                    }
                    Spacer()
                    Button(passo == totalPassos - 1 ? "Começar a usar" : "Continuar") {
                        if passo == totalPassos - 1 {
                            model.onboardedV2 = true
                        } else {
                            passo += 1
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                }
                .padding()
            }
            .navigationTitle("Orbe")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled()
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var conteudo: some View {
        switch passo {
        case 0:
            VStack(alignment: .leading, spacing: 16) {
                OrbVisualView(kind: model.visual, mood: .ocioso, level: 0.2)
                    .frame(height: 200)
                    .frame(maxWidth: .infinity)
                Text("Oi, Eduardo. Sou a Orbe 🔮")
                    .font(.title2.bold())
                Text("Agora eu converso por voz em tempo real, igual ao Jarvis — só que no seu iPhone e com o meu nome. Você pode me interromper falando por cima, pedir lembretes, anotações, pesquisas e mostrar fotos para eu olhar.")
                Text("São 6 passos rapidinhos. Quem já usava a Orbe não perde nada: endereço, token e conversa continuam salvos.")
                    .foregroundStyle(.secondary)
            }
        case 1:
            VStack(alignment: .leading, spacing: 14) {
                Text("Meu cérebro").font(.title2.bold())
                Text("O endereço do servidor e o token que você inventou. A chave do Gemini fica só lá, nunca no app.")
                    .foregroundStyle(.secondary)
                TextField("Endereço do servidor (https://…)", text: $model.backendURL)
                    .textFieldStyle(.roundedBorder)
                    .autocapitalization(.none)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                SecureField("Token de acesso", text: $model.backendToken)
                    .textFieldStyle(.roundedBorder)
                Button("Testar conexão") {
                    Task { await model.testConnection() }
                }
                .buttonStyle(.bordered)
                if !model.connectionStatus.isEmpty {
                    Text(model.connectionStatus).foregroundStyle(.secondary)
                }
            }
        case 2:
            VStack(alignment: .leading, spacing: 14) {
                Text("Microfone").font(.title2.bold())
                Text("Para conversar ao vivo, preciso ouvir você. Só ouço durante a conversa que você iniciar — nada de escuta escondida.")
                    .foregroundStyle(.secondary)
                Button("Permitir microfone") {
                    AVAudioApplication.requestRecordPermission { permitido in
                        DispatchQueue.main.async {
                            micStatus = permitido
                                ? "Microfone liberado ✅"
                                : "Sem microfone eu fico no modo texto. Dá para liberar depois nos Ajustes do iPhone."
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                if !micStatus.isEmpty {
                    Text(micStatus).foregroundStyle(.secondary)
                }
                Text("Dica: com fone de ouvido eu não ouço minha própria voz e a conversa fica mais lisa.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case 3:
            VStack(alignment: .leading, spacing: 14) {
                Text("Minha cara e minha voz").font(.title2.bold())
                HStack {
                    Text("Como te chamo")
                    Spacer()
                    TextField("Eduardo", text: $model.comoChamar)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 170)
                }
                Text("Visual").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))], spacing: 10) {
                    ForEach(OrbVisualKind.allCases) { visual in
                        Button {
                            model.visualRaw = visual.rawValue
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: visual.simbolo)
                                    .font(.title3)
                                Text(visual.rawValue)
                                    .font(.caption)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                model.visual == visual
                                    ? Color.purple.opacity(0.35)
                                    : Color.white.opacity(0.08)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
                OrbVisualView(kind: model.visual, mood: .falando, level: 0.5)
                    .frame(height: 170)
                    .frame(maxWidth: .infinity)
                Text("Voz").font(.headline)
                ForEach(OrbeVoices.todas) { voz in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(voz.apelido)
                            Text(voz.descricao)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            model.previewVoice(voz)
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .buttonStyle(.borderless)
                        if model.voiceName == voz.nomeGoogle {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.purple)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.voiceName = voz.nomeGoogle }
                }
            }
        case 4:
            VStack(alignment: .leading, spacing: 14) {
                Text("Minhas mãos").font(.title2.bold())
                Text("Você decide o que eu posso fazer. Tudo começa desligado — liga só o que quiser, dá para mudar depois na engrenagem.")
                    .foregroundStyle(.secondary)
                ForEach(OrbePermission.allCases) { permissao in
                    Toggle(isOn: Binding(
                        get: { tools.permitido(permissao) },
                        set: { tools.definir(permissao, $0) }
                    )) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(permissao.rawValue)
                                Text(permissao.detalhe)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: permissao.simbolo)
                        }
                    }
                }
            }
        default:
            VStack(alignment: .leading, spacing: 16) {
                OrbVisualView(kind: model.visual, mood: .falando, level: 0.6)
                    .frame(height: 200)
                    .frame(maxWidth: .infinity)
                Text("Tudo pronto, \(model.comoChamar.isEmpty ? "Eduardo" : model.comoChamar)!")
                    .font(.title2.bold())
                Text("Aperta o botão de conversa e fala: \"Orbe, que horas são?\" Depois testa: \"me lembra em 20 minutos de tirar o bolo\", \"anota aí: comprar ração\", \"pesquisa o preço da caneca de porcelana\".")
                Text("Se a conversa ao vivo falhar ou a cota gratuita acabar, eu caio para o modo texto com voz do iPhone, sem travar.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}
