// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "VibeBridge",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "DJIProtocol", path: "DJIProtocol"),
        .target(name: "NativeTouch", path: "NativeTouch", publicHeadersPath: "include"),
        .target(name: "RemoteAudioProtocol", path: "RemoteAudioProtocol"),
        .target(name: "HelperProtocol", path: "HelperProtocol"),
        .executableTarget(name: "VibeBridge", dependencies: ["RemoteAudioProtocol", "HelperProtocol", "NativeTouch", "DJIProtocol"],
                          path: "App", resources: [.copy("Resources/RemoteModels"), .copy("Resources/SiriRemote.png"),
                          .copy("Resources/SiriRemoteFirstGeneration.png"), .copy("Resources/OnboardingSky.png"),
                          .copy("Resources/DJIPractice"), .copy("Resources/CaretBubble.png")]),
        .executableTarget(name: "VibeBridgeHelper", dependencies: ["RemoteAudioProtocol", "HelperProtocol"],
                          path: "PrivilegedHelper", exclude: ["Info.plist"], linkerSettings: [
            .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                          "-Xlinker", "PrivilegedHelper/Info.plist"])
        ]),
        .target(name: "RadioFixtures", path: "Tests/RadioFixtures"),
        .testTarget(name: "DJITests", dependencies: ["VibeBridge", "DJIProtocol", "RadioFixtures"]),
        .testTarget(name: "VibeBridgeTests", dependencies: ["VibeBridge", "RemoteAudioProtocol"])
    ],
    swiftLanguageModes: [.v5]
)
