// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "flutter_litert",
    platforms: [
        .iOS("15.0")
    ],
    products: [
        .library(name: "flutter-litert", type: .dynamic, targets: ["flutter_litert"])
    ],
    dependencies: [
        .package(name: "FlutterFramework", path: "../FlutterFramework")
    ],
    targets: [
        // These xcframeworks must be produced with `xcodebuild -create-xcframework`,
        // which writes an Info.plist whose slice identifiers match the on-disk
        // directories. A hand-assembled build previously shipped a mismatch: the
        // Info.plist declared `ios-arm64_x86_64-simulator` while the actual dir and
        // (arm64-only) binary were `ios-arm64-simulator`, so SPM looked for a slice
        // that didn't exist ("There is no XCFramework found at ..."). Each per-slice
        // `.framework` bundle must also contain its own `Info.plist`, or SPM's embed
        // step fails ("framework did not contain an Info.plist"). Both were the
        // root cause of iOS SPM builds breaking; CocoaPods was unaffected because its
        // podspec rewrites the Info.plist at install time.
        //
        // The TensorFlowLite* simulator slices are arm64-only (Bazel
        // `--cpu=ios_sim_arm64`), so iOS-simulator SPM builds work on Apple
        // Silicon only. For x86_64 (Intel) simulator support, also build
        // `--cpu=ios_sim_x86_64`, lipo into a universal simulator slice, and
        // recreate the xcframework. (The LiteRt* targets below already ship
        // universal simulator slices: arm64 plus an empty x86_64 stub, see
        // scripts/wrap_litert_ios_frameworks.sh.)
        .binaryTarget(
            name: "TensorFlowLiteC",
            url: "https://github.com/google-ai-edge/flutter_litert/releases/download/tflite-ios-v2.21.0-xnn1/TensorFlowLiteC-spm.xcframework.zip",
            checksum: "f3165e8f5c4a44fce74ed9ea33db0ced1394b4034d12cb06ac7f0ae0e4c0bdba"
        ),
        .binaryTarget(
            name: "TensorFlowLiteCMetal",
            url: "https://github.com/google-ai-edge/flutter_litert/releases/download/tflite-ios-v2.21.0-xnn1/TensorFlowLiteCMetal-spm.xcframework.zip",
            checksum: "b0bfbdcfa8be4951d375dae6bfc614f80e5000758f48ff3d977dd640a862d02b"
        ),
        .binaryTarget(
            name: "TensorFlowLiteCCoreML",
            url: "https://github.com/google-ai-edge/flutter_litert/releases/download/coreml-ios-v1.2.0/TensorFlowLiteCCoreML-spm.xcframework.zip",
            checksum: "a16b908a36ad17cb520b6a79a8f81aa45b57e8c2abf970746686d3458b41aedd"
        ),
        // LiteRT Next runtime + Metal accelerator (CompiledModel API) are
        // bundled by package:litert's Dart build hook as LiteRt.framework and
        // LiteRtMetalAccelerator.framework.
        .target(
            name: "flutter_litert",
            dependencies: [
                .target(name: "TensorFlowLiteC"),
                .target(name: "TensorFlowLiteCMetal"),
                .target(name: "TensorFlowLiteCCoreML"),
                .target(name: "flutter_litert_delegate_symbols"),
                .target(name: "flutter_litert_custom_ops"),
                .target(name: "flutter_litert_npu_shim"),
                .product(name: "FlutterFramework", package: "FlutterFramework"),
            ],
            path: "Sources/flutter_litert",
            resources: [
                .process("PrivacyInfo.xcprivacy"),
            ],
            linkerSettings: [
                .linkedFramework("Metal", .when(platforms: [.iOS])),
                .linkedFramework("CoreML", .when(platforms: [.iOS])),
                .linkedFramework("Accelerate", .when(platforms: [.iOS])),
                .linkedLibrary("c++"),
            ]
        ),
        .target(
            name: "flutter_litert_delegate_symbols",
            dependencies: [
                .target(name: "TensorFlowLiteC"),
                .target(name: "TensorFlowLiteCMetal"),
                .target(name: "TensorFlowLiteCCoreML"),
            ],
            path: "Sources/flutter_litert_delegate_symbols",
            publicHeadersPath: "include"
        ),
        .target(
            name: "flutter_litert_custom_ops",
            dependencies: [
                .target(name: "TensorFlowLiteC"),
            ],
            path: "Sources/flutter_litert_custom_ops",
            publicHeadersPath: "include"
        ),
        // Registers flutter_litert's patched Core ML delegate as an explicit
        // LiteRT NPU accelerator. The patched CoreML binary is optional at
        // link time so an older cached binary target still builds and reports
        // NPU unsupported instead of failing the whole package link.
        .target(
            name: "flutter_litert_npu_shim",
            path: "Sources/flutter_litert_npu_shim",
            publicHeadersPath: "include"
        )
    ]
)
