# Nous Cut

[简体中文](../README.md) · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Português (Brasil)](README.pt-BR.md)

**Editor de vídeo móvel de código aberto com edição por conversa e linha do tempo manual.**

O Nous Cut foi feito para quem está começando a editar. Importe fotos e vídeos e peça algo como “silencie o segundo clipe e adicione legendas”, ou edite pela linha do tempo. Os dois modos compartilham o mesmo projeto. Você pode conferir a edição de teste da IA antes de aplicá-la.

## Capturas de tela

| Tela inicial do iOS | Edição por IA no iOS | Linha do tempo no iOS | Editor no Android |
| :---: | :---: | :---: | :---: |
| <img src="screenshots/ios-home.png" alt="Tela inicial do iOS" width="186"> | <img src="screenshots/ios-chat.png" alt="Edição por IA no iOS" width="186"> | <img src="screenshots/ios-timeline.png" alt="Linha do tempo no iOS" width="186"> | <img src="screenshots/android-editor.png" alt="Editor no Android" width="186"> |

## Dos arquivos ao vídeo final

1. Selecione fotos e vídeos. Consulte o guia de exemplos de comandos por ferramenta ou para o clipe selecionado.
2. Digite ou dite o que deseja. Quando a pessoa, o clipe ou o intervalo não estiverem claros, o editor pode pedir que você escolha.
3. Reproduza a edição de teste, aplique ou descarte o resultado e siga em qualquer um dos dois modos.
4. Salve um rascunho ou exporte em um formato disponível no aparelho.

## Recursos de edição

- **Linha do tempo e imagem.** Apare, divida, substitua, duplique e reordene clipes. Ajuste velocidade, congele ou inverta uma tomada e use sobreposições, transições, máscaras, filtros e quadros-chave.
- **Áudio e legendas.** Extraia áudio para uma faixa própria, edite pela forma de onda, ajuste volume e fades e gere legendas. O iOS importa SRT, ASS e WebVTT.
- **Recorte e limpeza no iOS.** Selecione o assunto automaticamente ou com um toque, refine a máscara com pincel, use chroma key ou remova uma área selecionada. A remoção de objetos em movimento tem limitações.
- **Vídeo de referência no iOS.** Analise cenas, quadros representativos, texto na tela, fala e batidas. Teste seus próprios arquivos nos espaços de substituição detectados. A disponibilidade dos links depende da origem.
- **Rascunhos e exportação.** Reabra projetos e desfaça ou refaça edições. O iOS exporta vídeo, GIF e Live Photos.

## Modelos e privacidade

Configure um endereço compatível com Chat Completions, uma chave de API e um modelo compatível com chamadas de ferramentas. É possível adicionar um modelo de visão. A linha do tempo e a exportação são processadas no aparelho. A conversa envia instruções e contexto relevante ao serviço escolhido. A análise visual pode enviar quadros selecionados. Os instaladores completos incluem os modelos locais de cada plataforma.

## Download e compilação

[Baixar a versão de prévia](https://github.com/ZFzzz/Nous-Cut/releases/tag/mobile-preview-2026-12-01) · [Instalação e verificação](install-preview.md). O iOS 0.4.0 requer iOS 16 ou superior em ARM64. Una as duas partes do IPA e assine o resultado novamente. O Android 0.1.1 tem um APK para aparelhos ARM64 com Android 8 ou mais recente.

O iOS usa SwiftUI e UIKit. O Android usa Kotlin e Jetpack Compose. Os dois usam o motor de edição Rust do Concat. [Compilar iOS](ios-source-build.md) · [Compilar Android](android-source-build.md) · [Contrato das ferramentas](../ai/concat-contract.json).

Estas são versões de prévia. A cobertura de recursos depende da plataforma. Tarefas longas, desempenho e resultados de modelos configurados pelo usuário continuam em avaliação.

## Licença, créditos e comentários

O Nous Cut é distribuído sob [AGPL-3.0-or-later](../LICENSE). O [Concat](https://github.com/jub0t/Concat) fornece o motor e a base do aplicativo Android. [OpenCut](https://github.com/OpenCut-app/OpenCut) e [OpenFilm](https://github.com/openfilm/openfilm) fornecem componentes de legendas. O fluxo de vídeo de referência se inspira no [OpenMontage](https://github.com/OpenMontageInc/OpenMontage). [Avisos de terceiros](../ios/ThirdPartyNotices.md).

Ao relatar um problema, informe a versão do app e do sistema, o aparelho, os passos e o resultado esperado. Oculte chaves de API e use mídia que possa compartilhar.
