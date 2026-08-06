// swift-tools-version: 6.0
import PackageDescription

// NOTE ON TESTS
// Xcode is not installed here, so XCTest.framework does not exist at all (it
// ships with Xcode, not the Command Line Tools). swift-testing IS present, but
// its framework and its interop dylib sit in two directories that are not on the
// default search path, so bare `swift test` fails with `no such module 'Testing'`.
//
// The search paths are supplied on the command line by `Scripts/test.sh` rather
// than baked in here: putting them in this manifest as `.unsafeFlags` makes the
// test target compile but silently stops SwiftPM's runner from executing it.
//
//     Run the tests with:  Scripts/test.sh

let package = Package(
    name: "Mosaic",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure, window-free logic: layout, gravity, decks, heuristics.
        // Everything most likely to be wrong lives here so it can be unit tested.
        .target(
            name: "MosaicCore",
            path: "Sources/MosaicCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // The app: PhotoKit, Core Animation, SwiftUI.
        .executableTarget(
            name: "Mosaic",
            dependencies: ["MosaicCore"],
            path: "Sources/Mosaic",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "MosaicTests",
            dependencies: ["MosaicCore"],
            path: "Tests/MosaicTests",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
