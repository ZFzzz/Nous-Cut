# Nous Cut

[简体中文](../README.md) · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Português (Brasil)](README.pt-BR.md)

**会話とタイムラインで編集できる、オープンソースのモバイル動画エディター。**

Nous Cut は動画編集を始めたばかりの人向けです。写真や動画を読み込み、「2 番目のクリップをミュートして字幕をつけて」と頼んだり、タイムラインで直接編集したりできます。どちらも同じプロジェクトを使い、AI の試し編集は確認してから適用できます。

## アプリ画面

| iOS ホーム | iOS 会話編集 | iOS タイムライン | Android エディター |
| :---: | :---: | :---: | :---: |
| <img src="screenshots/ios-home.png" alt="iOS ホーム" width="186"> | <img src="screenshots/ios-chat.png" alt="iOS 会話編集" width="186"> | <img src="screenshots/ios-timeline.png" alt="iOS タイムライン" width="186"> | <img src="screenshots/android-editor.png" alt="Android エディター" width="186"> |

## 素材を読み込んでから書き出すまで

1. 写真や動画を選びます。AI への頼み方は、ツールや選択中のクリップに応じた例を参照できます。
2. テキストまたは音声で指示します。人物、クリップ、時間範囲が曖昧なときは確認が表示されます。
3. 試し編集を再生し、適用または破棄します。その後はどちらのモードでも編集を続けられます。
4. 下書きに保存するか、端末で利用できる形式で書き出します。

## 主な編集機能

- **映像とタイムライン。** トリミング、分割、置換、複製、並べ替え、速度変更、逆再生、フリーズ、オーバーレイ、トランジション、マスク、フィルター、キーフレーム。
- **音声と字幕。** 音声を独立したトラックに抽出し、波形で確認しながら音量やフェードを調整できます。自動字幕に対応し、iOS では SRT、ASS、WebVTT を読み込めます。
- **iOS の切り抜きと除去。** 自動またはタップで被写体を選び、ブラシでマスクを調整できます。クロマキーと選択領域の除去にも対応します。動く被写体の動画除去には制約があります。
- **iOS の参考動画。** カット、代表フレーム、画面内テキスト、話し声、ビートを分析し、検出した差し替え枠に自分の素材を入れて試せます。リンク対応は取得元により異なります。
- **下書きと書き出し。** プロジェクトを再編集でき、取り消しとやり直しに対応します。iOS は動画、GIF、Live Photos を書き出せます。

## モデルとプライバシー

Chat Completions 互換の URL、API キー、ツール呼び出し対応モデルを設定します。必要に応じて画像認識モデルを指定できます。タイムラインと書き出しは端末で処理します。会話時は指示と必要なプロジェクト情報が指定先に送信され、画像認識に必要なフレームを送る場合があります。フル版には各 OS のローカルモデルが含まれます。

## 入手とビルド

[プレビューを入手](https://github.com/ZFzzz/Nous-Cut/releases/tag/mobile-preview-2026-12-01) · [インストールと検証](install-preview.md)。iOS 0.4.0 は iOS 16 以降の ARM64 端末に対応し、分割された IPA を結合して再署名します。Android 0.1.1 は Android 8 以降の ARM64 端末向け APK です。

iOS は SwiftUI と UIKit、Android は Kotlin と Jetpack Compose で構築し、両方で Concat の Rust エンジンを使います。 [iOS ビルド](ios-source-build.md) · [Android ビルド](android-source-build.md) · [ツール仕様](../ai/concat-contract.json)。

現在はプレビュー版です。機能はプラットフォームによって異なり、長時間処理、実機性能、ユーザーが指定したモデルの結果は検証中です。

## ライセンス、謝辞、フィードバック

Nous Cut は [AGPL-3.0-or-later](../LICENSE) で配布します。[Concat](https://github.com/jub0t/Concat) は編集エンジンおよび Android 版の基盤です。字幕機能は [OpenCut](https://github.com/OpenCut-app/OpenCut) と [OpenFilm](https://github.com/openfilm/openfilm) のコンポーネントを利用し、参考動画のワークフローは [OpenMontage](https://github.com/OpenMontageInc/OpenMontage) を参考にしています。 [サードパーティ通知](../ios/ThirdPartyNotices.md)。

不具合報告にはアプリと OS のバージョン、端末、再現手順、期待した結果を記載し、API キーを隠してください。
