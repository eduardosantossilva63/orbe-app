import SwiftUI

// Visuais animados da Orbe, inspirados nos 9 visuais do Jarvis de Windows,
// adaptados para SwiftUI/Canvas leve: 30 fps, pausa fora da tela e respeito
// ao "Reduzir Movimento" do iOS para não esquentar o iPhone.

enum OrbVisualKind: String, CaseIterable, Identifiable {
    case orbe = "Orbe clássico"
    case reator = "Reator HUD"
    case neural = "Cérebro neural"
    case galaxia = "Galáxia"
    case ondas = "Ondas de voz"
    case aurora = "Aurora"

    var id: String { rawValue }

    var simbolo: String {
        switch self {
        case .orbe: return "circle.circle.fill"
        case .reator: return "scope"
        case .neural: return "brain.head.profile"
        case .galaxia: return "sparkles"
        case .ondas: return "waveform"
        case .aurora: return "lightspectrum.horizontal"
        }
    }

    var corPrincipal: Color {
        switch self {
        case .orbe: return .purple
        case .reator: return .cyan
        case .neural: return .pink
        case .galaxia: return .indigo
        case .ondas: return .teal
        case .aurora: return .mint
        }
    }
}

enum OrbMood: Equatable {
    case ocioso
    case conectando
    case ouvindo
    case pensando
    case falando
    case erro

    var rotulo: String {
        switch self {
        case .ocioso: return "Pronta quando você estiver"
        case .conectando: return "Conectando…"
        case .ouvindo: return "Ouvindo você"
        case .pensando: return "Pensando…"
        case .falando: return "Falando"
        case .erro: return "Algo deu errado"
        }
    }
}

struct OrbVisualView: View {
    var kind: OrbVisualKind
    var mood: OrbMood
    /// Nível de áudio 0...1 (entrada quando ouvindo, saída quando falando).
    var level: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if reduceMotion || scenePhase != .active {
                canvas(time: 0)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    canvas(time: timeline.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Orbe, \(mood.rotulo)")
    }

    private var pulso: Double {
        // Respiração base + energia do áudio.
        let base: Double
        switch mood {
        case .ocioso: base = 0.04
        case .conectando, .pensando: base = 0.08
        case .ouvindo, .falando: base = 0.05
        case .erro: base = 0.0
        }
        return base + min(0.35, level * 0.45)
    }

    private func canvas(time: Double) -> some View {
        Canvas { context, size in
            let centro = CGPoint(x: size.width / 2, y: size.height / 2)
            let raioBase = min(size.width, size.height) / 2
            let respira = 1.0 + pulso * sin(time * 2.2) + level * 0.12
            let cor = mood == .erro ? Color.red : kind.corPrincipal

            switch kind {
            case .orbe:
                desenhaOrbe(context, centro, raioBase * 0.78 * respira, cor, time)
            case .reator:
                desenhaReator(context, centro, raioBase, cor, time)
            case .neural:
                desenhaNeural(context, centro, raioBase, cor, time)
            case .galaxia:
                desenhaGalaxia(context, centro, raioBase, cor, time)
            case .ondas:
                desenhaOndas(context, size, cor, time)
            case .aurora:
                desenhaAurora(context, centro, raioBase, cor, time)
            }
        }
    }

    // MARK: - Orbe clássico (esfera roxa com brilho)

    private func desenhaOrbe(_ ctx: GraphicsContext, _ c: CGPoint, _ r: Double,
                             _ cor: Color, _ t: Double) {
        // Halo externo
        for i in 0..<3 {
            let rr = r * (1.12 + Double(i) * 0.14 + level * 0.1)
            ctx.stroke(
                Path(ellipseIn: CGRect(x: c.x - rr, y: c.y - rr, width: rr * 2, height: rr * 2)),
                with: .color(cor.opacity(0.22 - Double(i) * 0.06)),
                lineWidth: 1.5
            )
        }
        let esfera = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        ctx.fill(esfera, with: .radialGradient(
            Gradient(colors: [cor.opacity(0.95), .indigo, .black]),
            center: CGPoint(x: c.x - r * 0.35, y: c.y - r * 0.4),
            startRadius: r * 0.08, endRadius: r * 1.15
        ))
        // Brilho especular
        let br = r * 0.32
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - r * 0.52, y: c.y - r * 0.62, width: br, height: br * 0.7)),
            with: .color(.white.opacity(0.35))
        )
        // Partículas orbitando
        for i in 0..<14 {
            let ang = t * 0.35 + Double(i) * (2 * .pi / 14)
            let orb = r * (1.18 + 0.08 * sin(t * 1.7 + Double(i)))
            let p = CGPoint(x: c.x + cos(ang) * orb, y: c.y + sin(ang) * orb * 0.92)
            let pr = 1.6 + level * 3
            ctx.fill(
                Path(ellipseIn: CGRect(x: p.x - pr, y: p.y - pr, width: pr * 2, height: pr * 2)),
                with: .color(cor.opacity(0.75))
            )
        }
    }

    // MARK: - Reator HUD (anéis ciano estilo Jarvis)

    private func desenhaReator(_ ctx: GraphicsContext, _ c: CGPoint, _ rBase: Double,
                               _ cor: Color, _ t: Double) {
        let r = rBase * 0.92
        // Anéis com arcos girando em sentidos opostos
        for (idx, fator) in [1.0, 0.82, 0.64].enumerated() {
            let rr = r * fator
            let velocidade = (idx % 2 == 0 ? 0.5 : -0.35) * (mood == .pensando ? 2.2 : 1.0)
            let inicio = Angle(radians: t * velocidade + Double(idx) * 1.1)
            var arco = Path()
            arco.addArc(center: c, radius: rr, startAngle: inicio,
                        endAngle: inicio + .degrees(250), clockwise: false)
            ctx.stroke(arco, with: .color(cor.opacity(0.85 - Double(idx) * 0.18)),
                       style: StrokeStyle(lineWidth: 3, lineCap: .round))
            // Marcas de escala
            for m in 0..<24 {
                let a = Double(m) * (2 * .pi / 24) + t * velocidade * 0.4
                let p1 = CGPoint(x: c.x + cos(a) * rr * 1.04, y: c.y + sin(a) * rr * 1.04)
                let p2 = CGPoint(x: c.x + cos(a) * rr * 1.10, y: c.y + sin(a) * rr * 1.10)
                var marca = Path()
                marca.move(to: p1)
                marca.addLine(to: p2)
                ctx.stroke(marca, with: .color(cor.opacity(0.4)), lineWidth: 1.2)
            }
        }
        // Núcleo
        let nucleo = r * 0.42 * (1 + pulso)
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - nucleo, y: c.y - nucleo,
                                   width: nucleo * 2, height: nucleo * 2)),
            with: .radialGradient(
                Gradient(colors: [.white, cor, cor.opacity(0.15)]),
                center: c, startRadius: 2, endRadius: nucleo
            )
        )
    }

    // MARK: - Cérebro neural (nós e sinapses)

    private func desenhaNeural(_ ctx: GraphicsContext, _ c: CGPoint, _ rBase: Double,
                               _ cor: Color, _ t: Double) {
        let r = rBase * 0.8
        // Posições pseudoaleatórias estáveis (semente fixa).
        var pontos: [CGPoint] = []
        var semente: UInt64 = 88172645463325252
        func aleatorio() -> Double {
            semente = semente &* 6364136223846793005 &+ 1442695040888963407
            return Double((semente >> 33) % 10000) / 10000.0
        }
        for _ in 0..<26 {
            let ang = aleatorio() * 2 * .pi
            let dist = sqrt(aleatorio()) * r
            pontos.append(CGPoint(x: c.x + cos(ang) * dist,
                                  y: c.y + sin(ang) * dist * 0.86))
        }
        // Sinapses entre vizinhos próximos, com pulso viajando.
        for i in pontos.indices {
            for j in pontos.indices where j > i {
                let dx = pontos[i].x - pontos[j].x
                let dy = pontos[i].y - pontos[j].y
                let d = sqrt(dx * dx + dy * dy)
                guard d < r * 0.62 else { continue }
                var linha = Path()
                linha.move(to: pontos[i])
                linha.addLine(to: pontos[j])
                ctx.stroke(linha, with: .color(cor.opacity(0.28)), lineWidth: 1)
                let fase = (t * 0.7 + Double(i * 7 + j) * 0.13)
                    .truncatingRemainder(dividingBy: 1)
                let px = pontos[i].x + (pontos[j].x - pontos[i].x) * fase
                let py = pontos[i].y + (pontos[j].y - pontos[i].y) * fase
                let pr = 2.0 + level * 2.5
                ctx.fill(
                    Path(ellipseIn: CGRect(x: px - pr, y: py - pr, width: pr * 2, height: pr * 2)),
                    with: .color(.white.opacity(0.8))
                )
            }
        }
        for (i, p) in pontos.enumerated() {
            let pr = 3.0 + 1.8 * sin(t * 2.4 + Double(i)) + level * 3
            ctx.fill(
                Path(ellipseIn: CGRect(x: p.x - pr, y: p.y - pr, width: pr * 2, height: pr * 2)),
                with: .color(cor.opacity(0.9))
            )
        }
    }

    // MARK: - Galáxia espiral

    private func desenhaGalaxia(_ ctx: GraphicsContext, _ c: CGPoint, _ rBase: Double,
                                _ cor: Color, _ t: Double) {
        let r = rBase * 0.92
        for braco in 0..<3 {
            for i in 0..<46 {
                let f = Double(i) / 46.0
                let ang = Double(braco) * (2 * .pi / 3) + f * 3.4 + t * 0.25
                let dist = f * r * (1 + level * 0.08)
                let tremida = sin(Double(i * 13 + braco * 7)) * r * 0.03
                let p = CGPoint(x: c.x + cos(ang) * dist + tremida,
                                y: c.y + sin(ang) * dist * 0.72)
                let pr = (1 - f) * 3.2 + 0.8 + level * 1.6
                ctx.fill(
                    Path(ellipseIn: CGRect(x: p.x - pr, y: p.y - pr, width: pr * 2, height: pr * 2)),
                    with: .color((i % 5 == 0 ? Color.white : cor).opacity(0.35 + (1 - f) * 0.6))
                )
            }
        }
        let nucleo = r * 0.16 * (1 + pulso * 1.6)
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - nucleo, y: c.y - nucleo * 0.8,
                                   width: nucleo * 2, height: nucleo * 1.6)),
            with: .radialGradient(
                Gradient(colors: [.white, cor.opacity(0.6), .clear]),
                center: c, startRadius: 1, endRadius: nucleo
            )
        )
    }

    // MARK: - Ondas de voz (barras)

    private func desenhaOndas(_ ctx: GraphicsContext, _ size: CGSize,
                              _ cor: Color, _ t: Double) {
        let barras = 27
        let largura = size.width / Double(barras)
        let meioY = size.height / 2
        for i in 0..<barras {
            let f = Double(i) / Double(barras - 1)
            let envelope = sin(f * .pi) // mais alto no meio
            let onda = 0.35 + 0.65 * abs(sin(t * 3.2 + Double(i) * 0.55))
            let altura = size.height * 0.62 * envelope * onda
                * (0.25 + level * 1.1 + (mood == .ocioso ? 0.12 : 0.3))
            let x = Double(i) * largura + largura * 0.22
            let ret = CGRect(x: x, y: meioY - altura / 2,
                             width: largura * 0.56, height: max(6, altura))
            ctx.fill(Path(roundedRect: ret, cornerRadius: largura * 0.28),
                     with: .color(cor.opacity(0.55 + envelope * 0.45)))
        }
    }

    // MARK: - Aurora (véus de luz)

    private func desenhaAurora(_ ctx: GraphicsContext, _ c: CGPoint, _ rBase: Double,
                               _ cor: Color, _ t: Double) {
        let cores: [Color] = [.mint, .teal, .purple, .pink]
        for (idx, corVela) in cores.enumerated() {
            var caminho = Path()
            let raio = rBase * (0.55 + Double(idx) * 0.13)
            let fase = t * (0.5 + Double(idx) * 0.16) + Double(idx) * 1.7
            for passo in 0...60 {
                let a = Double(passo) / 60.0 * 2 * .pi
                let ondulacao = 1 + 0.16 * sin(a * 3 + fase) + level * 0.22 * sin(a * 5 - fase)
                let p = CGPoint(x: c.x + cos(a) * raio * ondulacao,
                                y: c.y + sin(a) * raio * ondulacao * 0.88)
                if passo == 0 { caminho.move(to: p) } else { caminho.addLine(to: p) }
            }
            caminho.closeSubpath()
            ctx.stroke(caminho, with: .color(corVela.opacity(0.5)),
                       style: StrokeStyle(lineWidth: 10 + level * 14, lineCap: .round))
        }
        let nucleo = rBase * 0.2 * (1 + pulso)
        ctx.fill(
            Path(ellipseIn: CGRect(x: c.x - nucleo, y: c.y - nucleo,
                                   width: nucleo * 2, height: nucleo * 2)),
            with: .radialGradient(
                Gradient(colors: [.white.opacity(0.95), cor.opacity(0.35), .clear]),
                center: c, startRadius: 1, endRadius: nucleo
            )
        )
    }
}
