// swift-tools-version: 5.10
import PackageDescription

// WholescreenCore is everything that can be reasoned about without a screen: what is remembered,
// the model of the session, and what every key does. It talks to the Mac through one
// protocol (System), so the tests drive it with a stand-in. The executable is the Mac
// itself: windows by way of the Accessibility API, the layers, the keys.
let package = Package(
    name: "wholescreen",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "WholescreenCore"),
        .executableTarget(name: "wholescreen", dependencies: ["WholescreenCore"]),
        .testTarget(name: "WholescreenCoreTests", dependencies: ["WholescreenCore"]),
        .testTarget(name: "AppTests", dependencies: ["wholescreen"]),
    ]
)
