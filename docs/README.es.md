# Nous Cut

[简体中文](../README.md) · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Português (Brasil)](README.pt-BR.md)

**Editor de vídeo móvil de código abierto con edición por conversación y línea de tiempo manual.**

Nous Cut está pensado para quienes empiezan a editar. Importa fotos y vídeos y pide un cambio como «silencia el segundo clip y añade subtítulos», o edita directamente en la línea de tiempo. Ambos modos comparten proyecto. Puedes revisar la prueba de IA antes de aplicarla.

## Capturas de pantalla

| Inicio en iOS | Edición por IA en iOS | Línea de tiempo en iOS | Editor de Android |
| :---: | :---: | :---: | :---: |
| <img src="screenshots/ios-home.png" alt="Inicio en iOS" width="186"> | <img src="screenshots/ios-chat.png" alt="Edición por IA en iOS" width="186"> | <img src="screenshots/ios-timeline.png" alt="Línea de tiempo en iOS" width="186"> | <img src="screenshots/android-editor.png" alt="Editor de Android" width="186"> |

## De los archivos al vídeo final

1. Selecciona fotos y vídeos. La guía ofrece ejemplos de peticiones para cada herramienta y para el clip seleccionado.
2. Escribe o dicta lo que quieres. Si la persona, el clip o el intervalo no están claros, el editor te pide que elijas.
3. Reproduce la prueba, aplícala o descártala. Luego sigue editando en cualquiera de los dos modos.
4. Guarda un borrador o exporta en un formato disponible para tu dispositivo.

## Funciones de edición

- **Imagen y línea de tiempo.** Recorta, divide, sustituye, duplica y ordena clips. Cambia la velocidad, congela o invierte una toma y usa superposiciones, transiciones, máscaras, filtros y fotogramas clave.
- **Audio y subtítulos.** Extrae el audio a una pista independiente, edita con la forma de onda, ajusta el volumen y los fundidos y genera subtítulos. iOS permite importar SRT, ASS y WebVTT.
- **Recorte y limpieza en iOS.** Selecciona el sujeto de forma automática o con un toque, refina la máscara con un pincel, usa croma o elimina un área seleccionada. La eliminación de objetos en movimiento tiene limitaciones.
- **Vídeo de referencia en iOS.** Analiza planos, fotogramas representativos, texto visible, voz y ritmo. Prueba tus archivos en los espacios de sustitución detectados. La compatibilidad de los enlaces depende del origen.
- **Borradores y exportación.** Reabre proyectos, deshaz y reház cambios. iOS exporta vídeo, GIF y Live Photos.

## Modelos y privacidad

Configura un servicio compatible con Chat Completions, una clave API y un modelo que pueda llamar herramientas. Puedes añadir un modelo de visión. La línea de tiempo y la exportación se procesan en el dispositivo. Las solicitudes de chat envían tus instrucciones y el contexto pertinente al servicio elegido. El análisis visual puede incluir algunos fotogramas. Los instaladores completos incluyen los modelos locales de cada plataforma.

## Descarga y compilación

[Descargar la versión preliminar](https://github.com/ZFzzz/Nous-Cut/releases/tag/mobile-preview-2026-12-01) · [Instalación y verificación](install-preview.md). iOS 0.4.0 requiere iOS 16 o posterior en ARM64. Une las dos partes del IPA y vuelve a firmarlo. Android 0.1.1 se distribuye en un APK para dispositivos ARM64 con Android 8 o posterior.

La app iOS usa SwiftUI y UIKit. La app Android usa Kotlin y Jetpack Compose. Ambas usan el motor Rust de Concat. [Compilar iOS](ios-source-build.md) · [Compilar Android](android-source-build.md) · [Contrato de herramientas](../ai/concat-contract.json).

Son compilaciones preliminares. Las funciones dependen de la plataforma. Seguimos evaluando las tareas largas, el rendimiento y los resultados de los modelos configurados por el usuario.

## Licencia, créditos y comentarios

Nous Cut se distribuye bajo [AGPL-3.0-or-later](../LICENSE). [Concat](https://github.com/jub0t/Concat) aporta el motor y la base de Android. [OpenCut](https://github.com/OpenCut-app/OpenCut) y [OpenFilm](https://github.com/openfilm/openfilm) aportan componentes de subtítulos. El flujo de referencia se inspira en [OpenMontage](https://github.com/OpenMontageInc/OpenMontage). [Avisos de terceros](../ios/ThirdPartyNotices.md).

Al informar de un problema, incluye las versiones de la app y del sistema, el dispositivo, los pasos y el resultado esperado. Oculta las claves API y usa archivos que puedas compartir.
