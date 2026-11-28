// swift-tools-version: 5.8

// Xcode 또는 iPad의 Swift Playgrounds에서 바로 열 수 있는 앱 패키지.
// 실제 아이폰에서 실행하려면 Xcode > Signing & Capabilities 에서 Team 을 선택한다.

import PackageDescription
import AppleProductTypes

let package = Package(
    name: "AirMouse",
    platforms: [
        .iOS("16.0")
    ],
    products: [
        .iOSApplication(
            name: "AirMouse",
            targets: ["AppModule"],
            bundleIdentifier: "com.minsangkang.airmouse",
            displayVersion: "1.0",
            bundleVersion: "1",
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [
                .phone
            ],
            supportedInterfaceOrientations: [
                .portrait
            ],
            capabilities: [
                .localNetwork(purposeString: "같은 Wi-Fi에 있는 PC로 마우스 신호를 보내기 위해 필요합니다.")
            ]
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "."
        )
    ]
)
