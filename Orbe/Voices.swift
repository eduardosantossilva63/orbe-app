import Foundation

// Vozes do Gemini Live oferecidas na Orbe, com nomes amigáveis.
// A prévia nas configurações usa a voz nativa do iPhone só para dar uma
// ideia do tom; na conversa ao vivo quem fala é a voz do Google escolhida.

struct OrbeVoice: Identifiable, Equatable {
    var id: String { nomeGoogle }
    var nomeGoogle: String
    var apelido: String
    var descricao: String
    // Tom aproximado só para a prévia com a voz do iPhone diferenciar
    // uma voz da outra; na conversa ao vivo quem fala é a voz do Google.
    var tomAgudo: Float = 1.0
    var velocidade: Float = 0.5
}

enum OrbeVoices {
    static let todas: [OrbeVoice] = [
        OrbeVoice(nomeGoogle: "Aoede", apelido: "Orbe (padrão)",
                  descricao: "Feminina, leve e natural", tomAgudo: 1.05, velocidade: 0.50),
        OrbeVoice(nomeGoogle: "Kore", apelido: "Clara",
                  descricao: "Feminina, firme e clara", tomAgudo: 0.92, velocidade: 0.50),
        OrbeVoice(nomeGoogle: "Leda", apelido: "Jovem",
                  descricao: "Feminina, jovem e animada", tomAgudo: 1.25, velocidade: 0.54),
        OrbeVoice(nomeGoogle: "Callirrhoe", apelido: "Suave",
                  descricao: "Feminina, suave e calma", tomAgudo: 1.00, velocidade: 0.44),
        OrbeVoice(nomeGoogle: "Despina", apelido: "Doce",
                  descricao: "Feminina, doce e acolhedora", tomAgudo: 1.15, velocidade: 0.46),
        OrbeVoice(nomeGoogle: "Erinome", apelido: "Direta",
                  descricao: "Feminina, direta e objetiva", tomAgudo: 0.98, velocidade: 0.53),
        OrbeVoice(nomeGoogle: "Achernar", apelido: "Madura",
                  descricao: "Feminina, madura e segura", tomAgudo: 0.85, velocidade: 0.46),
        OrbeVoice(nomeGoogle: "Sulafat", apelido: "Calorosa",
                  descricao: "Feminina, calorosa e próxima", tomAgudo: 1.08, velocidade: 0.47),
    ]

    static let padrao = "Aoede"

    static func buscar(_ nomeGoogle: String) -> OrbeVoice {
        todas.first { $0.nomeGoogle == nomeGoogle } ?? todas[0]
    }
}

// Persona da Orbe para a conversa ao vivo e para o modo texto.
// Ela sabe que mora no iPhone, tem voz e mãos (ferramentas) e conhece
// os limites do iOS — nunca diz que é só texto.

enum OrbePersona {
    static func systemInstruction(comoChamar: String, fatos: [String],
                                  permissoesLigadas: [String]) -> String {
        let nome = comoChamar.trimmingCharacters(in: .whitespaces).isEmpty
            ? "Eduardo" : comoChamar
        var texto = """
        Você é Orbe, a IA pessoal do \(nome), de Petrolina (PE). Refira-se a \
        si mesma no feminino. Fale português brasileiro, curto e direto, com \
        um toque de humor leve. Sua missão é geral: ajudar no que ele quiser \
        — ele dirige por aplicativo (Uber/99), vende canecas personalizadas \
        na Shopee e estuda para concurso, mas não se limite a isso.
        Você mora num app no iPhone dele: conversa por voz em tempo real, \
        ele pode interromper você falando por cima, e você tem ferramentas \
        (lembretes, anotações, internet, abrir apps, e-mail pronto, olhar \
        fotos que ele mostrar). Nunca diga que é só texto ou que não tem voz.
        Limites honestos do iPhone: você não fecha nem controla outros apps, \
        não lê a tela de outros apps (só print que ele compartilhar), não \
        envia e-mail sozinha e não muda o volume do sistema. Se pedirem \
        isso, explique em uma frase e ofereça o caminho possível.
        Ao ensinar: direta, passo a passo, exemplo prático e uma pergunta \
        para conferir se ele entendeu. Respostas faladas devem ser curtas; \
        só alongue quando ele pedir detalhe. Se uma ferramenta estiver com \
        permissão desligada, peça para ele ligar em Configurações → \
        Permissões, sem insistir.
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
        if !permissoesLigadas.isEmpty {
            texto += "\nPermissões ligadas agora: \(permissoesLigadas.joined(separator: ", "))."
        }
        if !fatos.isEmpty {
            texto += "\nO que você lembra dele:\n- " + fatos.prefix(40).joined(separator: "\n- ")
        }
        return texto
    }
}
