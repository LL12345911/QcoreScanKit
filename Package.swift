// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QcoreScanKit",
    platforms: [
        .iOS(.v15)
    ],
    products: [
        .library(name: "QcoreScanKit", targets: ["QcoreScanKit"])
    ],
    targets: [
        .target(
            name: "QcoreScanKit",
            path: "QcoreScanKit",
            exclude: ["PrivacyInfo.xcprivacy", "Classes/QcoreScanKit.h"],
            sources: ["Classes/Core", "Classes/Scanner"],
            resources: [
                .process("Assets")
            ],
            publicHeadersPath: "Classes/Core/Public",
            cSettings: [
                .headerSearchPath("Classes/Core/Public"),
                .headerSearchPath("Classes/Core/Geom"),
                .headerSearchPath("Classes/Core/ImageProc"),
                .headerSearchPath("Classes/Core/Decoder"),
                .headerSearchPath("Classes/Core/Detector"),
                .headerSearchPath("Classes/Core/OneD"),
                .headerSearchPath("Classes/Core/TwoD"),
                .headerSearchPath("Classes/Core/MaxiCode"),
                .headerSearchPath("Classes/Core/Watermark"),
                .headerSearchPath("Classes/Scanner")
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("UIKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("CoreImage"),
                .linkedFramework("PhotosUI"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Vision")
            ]
        )
    ]
)
