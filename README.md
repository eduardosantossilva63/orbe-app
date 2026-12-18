# Orbe v2 — app iPhone

A Orbe é a IA pessoal do Eduardo. A v2 traz para o iPhone a experiência do
Jarvis de Windows em português (projeto aberto de Mateus Miranda,
github.com/mateusmirandaia/jarvis, licença MIT — inspiração de
funcionalidades; código próprio, adaptado ao iOS), mantendo o nome Orbe.

## O que ela faz

- **Conversa por voz em tempo real** (Gemini Live): fala, ela responde
  falando, dá para interromper por cima (barge-in), com transcrição ao vivo
  e reconexão automática retomando a conversa.
- **6 visuais animados** que pulsam ouvindo/pensando/falando: Orbe clássico,
  Reator HUD, Cérebro neural, Galáxia, Ondas de voz e Aurora.
- **8 vozes** do Gemini Live para escolher, com prévia.
- **Ferramentas com permissões** (tudo desligado por padrão, igual ao
  Jarvis): lembretes e timers com notificação, anotações, abrir sites e
  pesquisar, ler/resumir páginas e PDFs, abrir outros apps, e-mail pronto
  (nunca envia sozinha), criar arquivo de texto, olhar foto/print que o
  Eduardo mostrar, ler documento escolhido, guardar fatos na memória.
- **Configuração guiada em 6 passos** na primeira abertura e engrenagem
  completa depois.
- **Modo texto** com voz nativa do iPhone como reserva, histórico salvo.

## Arquitetura

- `Orbe/` — SwiftUI: `ContentView` (telas), `LiveSession` (motor Gemini
  Live: WebSocket, mic PCM16 16 kHz, playback 24 kHz, barge-in,
  reconexão), `OrbVisuals`, `Tools` (ferramentas/permissões),
  `BrainClient`, `SettingsViews`, `Voices`, `UIKitBridges`,
  `SpeechRecognizer` (reserva).
- Cérebro: Cloudflare Worker (pasta `backend-cloudflare` do projeto).
  A chave do Gemini fica só no Worker; ele cunha um token efêmero com o
  setup travado e o app conecta direto ao Google. Nenhum segredo no app
  nem neste repositório.
- `project.yml` — XcodeGen; bundle `com.eduardo.Orbe` (atualiza por cima
  da v1 preservando configurações e histórico).
- `.github/workflows/build-ipa.yml` — compila num Mac da nuvem do GitHub
  e entrega `Orbe.ipa` sem assinatura para o AltStore assinar.

## Limites do iOS (honestos)

- Não fecha nem controla outros apps; não lê a tela de outros apps (só
  print compartilhado); não envia e-mail sozinha; não muda o volume do
  sistema. Abrir apps depende de URL scheme público.
- Só ouve durante a conversa aberta pelo Eduardo. Sem escuta escondida.
- Assinatura gratuita: 7 dias, máx. 3 apps sideloaded.
- Plano gratuito do Gemini: cota diária de sessões ao vivo e o conteúdo
  pode ser usado pelo Google para melhorar os produtos — nada de senhas
  ou dados sensíveis na conversa.
