# Orbe — app iPhone (corpo)

App SwiftUI da Orbe, a IA pessoal do Eduardo: conversa por texto e voz
em pt-BR, histórico salvo no aparelho e resposta falada. O cérebro
(persona, memória e modelo Gemini) roda no backend, fora do iPhone —
por isso o aparelho portátil futuro reaproveita tudo.

## Estrutura

- `project.yml` — descrição do projeto; o XcodeGen gera o `.xcodeproj`
- `Orbe/` — código do app (chat, voz, configurações, ícone)
- `.github/workflows/build-ipa.yml` — compila num Mac da nuvem do GitHub

## O que o app faz hoje

- Aperta o microfone, fala, a Orbe entende e responde falando
- Chat por texto com histórico guardado no iPhone
- Configurações: endereço do servidor, token, voz liga/desliga,
  testar conexão e apagar conversa
- Permissões de microfone e reconhecimento de fala já declaradas

## Antes de usar: o cérebro precisa estar online

O app conversa com o backend pelo endereço configurado na engrenagem.
Sem um servidor acessível pela internet (HTTPS) e o token certo, ela
responde que não conseguiu falar com o cérebro. Rodar o backend só no
computador de casa não alcança o iPhone fora do Wi-Fi.

## Caminho A — você tem um Mac

1. Instale o XcodeGen: `brew install xcodegen`
2. Nesta pasta: `xcodegen generate` e abra `Orbe.xcodeproj`
3. Em **Signing & Capabilities**, escolha seu Apple ID (Personal Team).
4. Conecte o iPhone, selecione-o como destino e rode (⌘R).
5. Abra a engrenagem no app e preencha o endereço do servidor e o token.

Conta gratuita funciona, mas o app expira em 7 dias e precisa rodar de
novo pelo Xcode. No máximo 3 apps desse tipo por aparelho.

## Caminho B — sem Mac (GitHub compila, iPhone assina)

1. Crie um repositório no GitHub e suba esta pasta (público compila de
   graça; privado consome minutos pagos de Mac).
2. Aba **Actions** → **Compilar IPA** → **Run workflow**. Baixe o
   artefato `Orbe-ipa` e descompacte o `.ipa`.
3. Instale o **SideStore** ou **AltStore** no iPhone (a instalação
   inicial pede um computador Windows ou Mac uma única vez, via cabo).
4. Abra o `.ipa` no SideStore/AltStore e assine com seu Apple ID.
   Ative o **Modo Desenvolvedor** em Ajustes → Privacidade e Segurança,
   se o iOS pedir.
5. Abra a Orbe, autorize microfone e fala, e configure o servidor.

Com conta gratuita a assinatura vale 7 dias; o SideStore/AltStore
renova sozinho se estiver configurado. Nunca digite seu Apple ID num
Mac alugado na nuvem — a assinatura acontece só no seu iPhone.

## Limites honestos

- Este projeto ainda não foi compilado num Mac de verdade nem testado
  num iPhone real. A primeira compilação pode revelar ajustes.
- A voz é a nativa do iOS: grátis e rápida, mas um pouco robótica.
  Voz mais natural entra depois, trocando só a peça que fala.
- Ela não fica ouvindo em segundo plano: precisa abrir o app e apertar
  o microfone. O aparelho portátil resolve isso com botão físico.
