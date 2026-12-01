// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ScanDesk",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ScanDesk",
            path: "Sources/ScanDesk",
            linkerSettings: [
                .linkedFramework("Vision"),
                .linkedFramework("PDFKit"),
                .linkedFramework("UserNotifications"),
            ]
        )
    ]
)
