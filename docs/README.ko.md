# Nous Cut

[简体中文](../README.md) · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [Português (Brasil)](README.pt-BR.md)

**대화와 타임라인으로 편집할 수 있는 오픈 소스 모바일 동영상 편집기.**

Nous Cut은 영상 편집이 처음인 사람을 위해 만들었습니다. 사진과 영상을 불러온 뒤 “두 번째 클립을 음소거하고 자막을 넣어 줘”라고 요청하거나 타임라인에서 직접 편집할 수 있습니다. 두 모드는 같은 프로젝트를 사용하며, AI 시안을 재생해 본 뒤 적용할 수 있습니다.

## 앱 화면

| iOS 홈 | iOS 대화 편집 | iOS 타임라인 | Android 편집기 |
| :---: | :---: | :---: | :---: |
| <img src="screenshots/ios-home.png" alt="iOS 홈" width="186"> | <img src="screenshots/ios-chat.png" alt="iOS 대화 편집" width="186"> | <img src="screenshots/ios-timeline.png" alt="iOS 타임라인" width="186"> | <img src="screenshots/android-editor.png" alt="Android 편집기" width="186"> |

## 소스에서 완성 영상까지

1. 사진과 영상을 선택합니다. 도구나 선택한 클립에 맞는 요청 예시를 참고할 수 있습니다.
2. 텍스트나 음성으로 요청합니다. 인물, 클립, 시간 범위가 모호하면 편집기가 확인을 요청합니다.
3. AI 시안을 재생하고 적용하거나 버립니다. 이후 두 편집 모드 중 하나에서 작업을 이어갑니다.
4. 초안으로 저장하거나 기기가 지원하는 형식으로 내보냅니다.

## 주요 기능

- **타임라인과 영상.** 자르기, 분할, 교체, 복제, 순서 변경, 속도 변경, 역재생, 프레임 고정, 오버레이, 전환, 마스크, 필터, 키프레임.
- **오디오와 자막.** 독립 트랙으로 오디오를 추출하고 파형을 보며 볼륨과 페이드를 조절할 수 있습니다. 자동 자막을 지원하며 iOS에서는 SRT, ASS, WebVTT를 가져올 수 있습니다.
- **iOS 배경 제거와 보정.** 피사체를 자동으로 선택하거나 직접 탭하고 브러시로 마스크를 수정할 수 있습니다. 크로마 키와 선택 영역 제거를 지원합니다. 움직이는 대상의 제거에는 제약이 있습니다.
- **iOS 참고 영상.** 샷, 대표 프레임, 화면의 글자, 음성, 비트를 분석하고 감지한 교체 영역에 내 소스를 넣어 볼 수 있습니다. 링크 지원은 출처에 따라 달라집니다.
- **초안과 내보내기.** 초안을 다시 열고 실행 취소 및 다시 실행을 할 수 있습니다. iOS는 동영상, GIF, Live Photo를 지원합니다.

## 모델과 개인정보

Chat Completions 호환 주소와 API 키, 도구 호출을 지원하는 편집 모델을 설정합니다. 필요하면 비전 모델을 추가합니다. 타임라인과 내보내기는 기기에서 처리합니다. 대화 요청에는 지시와 관련 프로젝트 정보가 포함되며 비전 분석에는 일부 프레임이 전송될 수 있습니다. 전체 설치본에는 플랫폼별 로컬 모델이 들어 있습니다.

## 다운로드 및 빌드

[미리보기 버전 다운로드](https://github.com/ZFzzz/Nous-Cut/releases/tag/mobile-preview-2026-12-01) · [설치 및 검증](install-preview.md). iOS 0.4.0은 iOS 16 이상 ARM64 기기용이며, 두 IPA 조각을 합치고 다시 서명합니다. Android 0.1.1은 Android 8 이상 ARM64 기기용 단일 APK입니다.

iOS는 SwiftUI와 UIKit, Android는 Kotlin과 Jetpack Compose를 사용합니다. 두 앱은 Concat Rust 편집 엔진을 공유합니다. [iOS 빌드](ios-source-build.md) · [Android 빌드](android-source-build.md) · [도구 계약](../ai/concat-contract.json).

현재 미리보기 단계입니다. 기능은 플랫폼에 따라 다르며 장시간 작업, 실제 기기 성능, 사용자가 설정한 모델의 결과를 계속 검증하고 있습니다.

## 라이선스, 크레딧, 피드백

Nous Cut은 [AGPL-3.0-or-later](../LICENSE)로 배포됩니다. [Concat](https://github.com/jub0t/Concat)은 편집 엔진과 Android 앱의 기반입니다. [OpenCut](https://github.com/OpenCut-app/OpenCut)과 [OpenFilm](https://github.com/openfilm/openfilm)의 자막 구성 요소를 사용하며 참고 영상 흐름은 [OpenMontage](https://github.com/OpenMontageInc/OpenMontage)를 참고했습니다. [서드파티 고지](../ios/ThirdPartyNotices.md).

문제를 보고할 때 앱 및 OS 버전, 기기, 재현 단계, 예상 결과를 알려 주세요. API 키를 가리고 공유 가능한 소스를 사용해 주세요.
