# HiDPI Override

A macOS menu bar app for trying HiDPI modes on external displays and managing per-model display overrides. Built with Swift, SwiftUI and CoreGraphics. No third-party packages.

외장 모니터에서 macOS가 제공하는 HiDPI 해상도와 주사율을 확인하고 시험할 수 있는 메뉴 막대 앱입니다. 모드를 추가하려면 디스플레이 설정 파일(Override)을 미리 보고 백업한 뒤 적용할 수 있습니다. 앱 화면은 한국어로 제공됩니다.

## 로컬 빌드와 실행

macOS 14 이상을 대상으로 하며 Swift 6과 macOS SDK가 포함된 Xcode 또는 Command Line Tools가 필요합니다. 저장소 루트에서 실행하세요.

```sh
cd HiDPIOverrideApp
swift test
./scripts/build_app.sh release
open build/HiDPIOverride.app
```

빌드할 때 아이콘을 생성하고 로컬 실행용으로 서명합니다. 실행하면 상단 메뉴 막대에 모니터 아이콘이 나타납니다. 응용 프로그램 폴더에 설치하려면 같은 디렉터리에서 `./scripts/build_app.sh release --install`을 실행하세요.

### 읽기 전용 진단

```sh
build/HiDPIOverride.app/Contents/MacOS/HiDPIOverride --diagnostics
```

진단은 연결된 디스플레이와 첫 번째 외장 모니터의 기본 프리셋 노출 여부를 확인합니다. 결과에는 장치 정보가 포함될 수 있으므로 공유 전에 확인하세요.

## 사용 전 확인

1. **모드 전환** — 먼저 메뉴 막대에서 사용 가능한 모드를 선택하세요. 15초 안에 유지를 선택하면 저장합니다. 응답이 없으면 이전 모드로 복원을 시도합니다.
2. **Override 설정** — 필요한 모드가 없을 때만 관리 창을 여세요. 기본 프리셋은 3440×1440 울트라와이드용입니다. 모니터에 맞는 화면비와 해상도를 선택하고 미리보기에서 적용 대상을 확인하세요.
3. **백업과 복원** — 파일 변경에는 관리자 인증이 필요합니다. 기존 설정을 따로 보관하고, 같은 모델의 다른 모니터에도 영향이 있는지 확인하세요. 변경 후 재연결이나 재시작이 필요할 수 있습니다.

> **주의** — 이 앱은 실험용입니다. 사용할 수 있는 모드는 Mac과 모니터, 연결 방식에 따라 달라집니다. 15초 복원은 임시 모드 전환에만 적용됩니다. 디스크에 저장한 Override에는 적용되지 않습니다.

화면이 돌아오지 않으면 내장 화면이나 다른 모니터를 이용하세요. 관리 창의 **검증 · 백업** 탭에서 대상 모델의 이전 백업을 확인하고 복원하세요. 이전 설정이 없었다면 이 앱이 만든 대상 파일인지 확인한 후 **원복**을 사용하세요. 원복은 현재 설정 파일을 백업한 뒤 제거합니다. 대상이 불확실하면 파일을 삭제하지 마세요.

## License

[Apache License 2.0](LICENSE) · [NOTICE](NOTICE)
