# Nous Cut

[简体中文](../README.md) · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Português (Brasil)](README.pt-BR.md)

**基於 Concat 的開源行動影音剪輯器，提供對話剪輯與自由剪輯。**

Nous Cut 為剪輯新手設計。匯入照片和影片後，可以說「把第二段原聲關掉，再加上字幕」，也可以直接在時間軸操作。兩種模式使用同一個專案，AI 試剪可先預覽，再決定是否套用。

## App 截圖

| iOS 首頁 | iOS 對話剪輯 | iOS 自由剪輯 | Android 編輯器 |
| :---: | :---: | :---: | :---: |
| <img src="screenshots/ios-home.png" alt="iOS 首頁" width="186"> | <img src="screenshots/ios-chat.png" alt="iOS 對話剪輯" width="186"> | <img src="screenshots/ios-timeline.png" alt="iOS 自由剪輯" width="186"> | <img src="screenshots/android-editor.png" alt="Android 編輯器" width="186"> |

## 從素材到成片

1. 從相簿選取照片與影片。可以先參考「怎麼和 AI 說」的工具與素材範例。
2. 以文字或語音說明需求。人物、片段或時間範圍不明確時，編輯器會請你選擇。
3. 播放試剪，選擇套用或放棄，然後回到對話或自由剪輯繼續調整。
4. 將專案留在草稿箱，或使用裝置支援的格式匯出。

## 剪輯功能

- **時間軸與畫面。** 支援修剪、分割、替換、複製、排序、變速、倒放、定格、子母畫面、轉場、遮罩、濾鏡和關鍵影格。
- **音訊與字幕。** 將影片音訊擷取到獨立音軌，依波形編輯，調整音量和淡入淡出，並產生字幕。iOS 支援匯入 SRT、ASS 與 WebVTT。進階音訊工具依平台而異。
- **iOS 去背與修圖。** 自動或點選主體，使用筆刷修整遮罩、色度去背，或消除選定區域。移動物體消除與複雜版面還原仍有侷限。
- **iOS 參考影片。** 分析鏡頭、代表影格、畫面文字、口播與節拍，再用自己的素材試剪可辨識的替換區。連結支援視來源而定。
- **草稿與匯出。** 可重新開啟專案、復原和重做。iOS 可匯出影片、GIF 和原況照片。

## 模型與隱私

在設定中填入相容 Chat Completions 的服務網址、API Key 和支援工具呼叫的剪輯模型，也可另選視覺模型。時間軸與匯出在裝置上運行。對話會將指令和必要專案資訊送到你選擇的服務，視覺分析可能傳送相關畫格。完整版已隨附各平台的本機模型。

## 下載與建置

[預覽版下載](https://github.com/ZFzzz/Nous-Cut/releases/tag/mobile-preview-2026-12-01) · [安裝與校驗](install-preview.md)。iOS 0.4.0 支援 iOS 16 以上 ARM64 裝置，兩個 IPA 分卷合併後須重新簽署。Android 0.1.1 提供適用於 Android 8 以上 ARM64 裝置的單一 APK。

iOS 採用 SwiftUI 與 UIKit，Android 採用 Kotlin 與 Jetpack Compose，兩端共用 Concat Rust 剪輯引擎。[iOS 建置](ios-source-build.md) · [Android 建置](android-source-build.md) · [工具契約](../ai/concat-contract.json)。

目前為預覽版。功能依平台而異，長任務、裝置效能和自訂模型的結果仍在驗證。

## 授權、致謝與回報

Nous Cut 使用 [AGPL-3.0-or-later](../LICENSE)。[Concat](https://github.com/jub0t/Concat) 提供引擎及 Android 客戶端基礎。[OpenCut](https://github.com/OpenCut-app/OpenCut) 與 [OpenFilm](https://github.com/openfilm/openfilm) 提供字幕元件，參考影片流程借鑑 [OpenMontage](https://github.com/OpenMontageInc/OpenMontage)。[第三方聲明](../ios/ThirdPartyNotices.md)。

回報問題時，請提供 App 版本、裝置、系統、重現步驟與預期結果。請移除 API Key，並使用可公開的素材。
