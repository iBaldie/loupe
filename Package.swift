// swift-tools-version:5.9
// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Liam Baldwin
import PackageDescription

// MuPDF comes from Homebrew at build time (/opt/homebrew); scripts/bundle.sh copies
// libmupdf and its dependency dylibs into the .app so the result is self-contained.
let brew = "/opt/homebrew"

let package = Package(
    name: "Loupe",
    // Homebrew MuPDF dylibs are built for macOS 26, so that is the minimum.
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Loupe", targets: ["Loupe"]),
        .executable(name: "ppvcli", targets: ["ppvcli"]),
    ],
    targets: [
        .target(
            name: "CMuPDFShim",
            path: "Sources/CMuPDFShim",
            cSettings: [.unsafeFlags(["-I\(brew)/include", "-O2", "-Wall"])],
            linkerSettings: [.unsafeFlags(["-L\(brew)/lib", "-lmupdf"])]
        ),
        .target(name: "PrintCore", dependencies: ["CMuPDFShim"], path: "Sources/PrintCore"),
        .executableTarget(
            name: "Loupe",
            dependencies: ["PrintCore"],
            path: "Sources/Loupe",
            linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("PDFKit"), .linkedFramework("UniformTypeIdentifiers"), .linkedFramework("CoreServices")]
        ),
        .executableTarget(name: "ppvcli", dependencies: ["PrintCore"], path: "Sources/ppvcli"),
    ]
)
