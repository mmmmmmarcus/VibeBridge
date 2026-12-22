// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "VibeBridge",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "RemoteAudioProtocol", path: "RemoteAudioProtocol"),
        .target(name: "HelperProtocol", path: "HelperProtocol"),
        .executableTarget(name: "VibeBridge", dependencies: ["RemoteAudioProtocol", "HelperProtocol"], path: "App"),
        .executableTarget(name: "VibeBridgeHelper", dependencies: ["RemoteAudioProtocol", "HelperProtocol"],
                          path: "PrivilegedHelper", exclude: ["Info.plist"], linkerSettings: [
            .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                          "-Xlinker", "PrivilegedHelper/Info.plist"])
        ]),
        .testTarget(name: "VibeBridgeTests", dependencies: ["VibeBridge", "RemoteAudioProtocol"])
    ],
    swiftLanguageModes: [.v5]
)
