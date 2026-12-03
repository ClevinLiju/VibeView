// swift-tools-version:6.0
import PackageDescription

// Release builds of vibeview-check: MolChecks uses `@testable import` for some modules, which only resolves
// when those modules are compiled with -enable-testing (debug builds do that automatically). Without this,
// `swift build -c release` fails with "unable to resolve Swift module dependency to a compatible module".
let testable: [SwiftSetting] = [.unsafeFlags(["-enable-testing"], .when(configuration: .release))]

#if os(Linux)
// MARK: - Linux (Ubuntu): GTK 4 + OpenGL front end
//
// The scientific modules (MolCore, MolIO, MolBuild, MolAnalysis, MolCompute, MolCommand) are shared unchanged
// with macOS. Apple-only frameworks are replaced by:
//   simd        -> Sources/LinuxCompat/simd         (same API: simd_dot, simd_quatd, simd_double3x3, …)
//   Accelerate  -> Sources/LinuxCompat/Accelerate   (vDSP subset + CBLAS from the system libblas/OpenBLAS)
//   SceneKit    -> Sources/MolRender/GL             (OpenGL 3.3 core renderer, EGL for offscreen rendering)
//   SwiftUI/AppKit -> Sources/VibeViewLinux         (GTK 4 application)

/// MolRender files that need SceneKit/AppKit/Metal (the macOS renderer); the Linux build uses MolRender/GL instead.
let sceneKitRenderFiles = [
    "AnimationExporter.swift", "AtomLayer.swift", "BondLayer.swift", "DisplacementArrows.swift", "FrameProbe.swift",
    "GPUVibration.swift", "HighlightLayer.swift", "HoverTooltip.swift", "ImageExporter.swift", "Isosurface.swift",
    "LabelLayer.swift", "Lighting.swift", "MaterialLibrary.swift", "MeasurementLayer.swift", "MergedGeometry.swift",
    "MoleculeRenderer.swift", "MoleculeSceneView.swift", "OutlineTechnique.swift", "PickingController.swift",
    "RendererFeatures.swift", "TrajectoryPlayer.swift", "UnitCellLayer.swift", "VibrationAnimator.swift",
    "CameraController.swift", "CartoonNode.swift", "RenderMetrics+SceneKit.swift",
    "AxisGizmo.swift", "ResidueFocus.swift", "SymmetryLayer.swift", "OverlayLayers.swift",   // 0.5.2 (SceneKit / SwiftUI)
]

/// MolChecks files that drive the SceneKit renderer directly (macOS only).
let sceneKitCheckFiles = [
    "RenderChecks.swift", "RenderChecks+Visual.swift", "RenderChecks+Orbitals.swift", "RenderChecks+Features.swift",
    "RenderChecks+Cartoon.swift", "RenderChecks+Kekule.swift", "RenderChecks+Scene.swift", "RenderChecks+Interaction.swift",
    "RenderChecks+Media.swift", "RenderChecks+Vibration.swift",
]

let package = Package(
    name: "VibeView",
    products: [
        .executable(name: "VibeView", targets: ["VibeViewLinux"]),
        .executable(name: "vibeview-check", targets: ["MolChecks"]),
        .executable(name: "vibeview-mcp", targets: ["VibeViewMCP"]),
        .library(name: "MolCore", targets: ["MolCore"]),
        .library(name: "MolIO", targets: ["MolIO"]),
    ],
    targets: [
        // Linux replacements for Apple frameworks.
        .target(name: "simd", path: "Sources/LinuxCompat/simd"),
        .systemLibrary(name: "CBLAS", path: "Sources/LinuxCompat/CBLAS"),
        .target(name: "Accelerate", dependencies: ["CBLAS"], path: "Sources/LinuxCompat/Accelerate"),
        .systemLibrary(name: "CGL", path: "Sources/LinuxCompat/CGL", pkgConfig: "egl"),
        .systemLibrary(name: "CCairo", path: "Sources/LinuxCompat/CCairo", pkgConfig: "cairo"),
        .systemLibrary(name: "CPixbuf", path: "Sources/LinuxCompat/CPixbuf", pkgConfig: "gdk-pixbuf-2.0"),
        .systemLibrary(name: "CGtk", path: "Sources/LinuxCompat/CGtk", pkgConfig: "gtk4",
                       providers: [.apt(["libgtk-4-dev"])]),
        .target(name: "CGtkShim", dependencies: ["CGtk"], path: "Sources/LinuxCompat/CGtkShim"),

        // Shared scientific core (identical sources on macOS and Linux).
        .target(name: "MolCore", dependencies: ["simd"], swiftSettings: testable),
        .target(name: "MolIO", dependencies: ["MolCore", "simd"], swiftSettings: testable),
        .target(name: "MolBuild", dependencies: ["MolCore", "simd", "Accelerate"], swiftSettings: testable),
        .target(name: "MolAnalysis", dependencies: ["MolCore", "MolIO", "simd", "Accelerate"], swiftSettings: testable),
        .target(name: "MolCompute", dependencies: ["MolCore", "MolIO", "MolBuild"], swiftSettings: testable),
        .target(name: "MolCommand", dependencies: ["MolCore", "MolIO"], swiftSettings: testable),

        // Renderer: the platform-neutral MolRender files plus the OpenGL backend in MolRender/GL.
        .target(name: "MolRender", dependencies: ["MolCore", "MolAnalysis", "simd", "CGL", "CCairo", "CPixbuf"],
                exclude: sceneKitRenderFiles, swiftSettings: testable),

        // AI agents: socket path, 0600 Unix-domain listener and wire format shared by the app and vibeview-mcp.
        .target(name: "AgentKit"),
        // MCP server (stdio) that AI agents launch; forwards tool calls to the running app's agent socket.
        .executableTarget(name: "VibeViewMCP", dependencies: ["AgentKit"]),

        // GTK 4 application.
        .executableTarget(
            name: "VibeViewLinux",
            dependencies: ["MolCore", "MolIO", "MolBuild", "MolAnalysis", "MolRender", "MolCompute", "MolCommand",
                           "CGtk", "CGtkShim", "CGL", "CCairo", "simd", "AgentKit"],
            resources: [.copy("Resources")]
        ),
        .executableTarget(
            name: "MolChecks",
            dependencies: ["MolCore", "MolIO", "MolBuild", "MolAnalysis", "MolRender", "MolCompute", "MolCommand", "simd", "AgentKit"],
            exclude: sceneKitCheckFiles,
            resources: [.copy("TestData")]
        ),
    ],
    swiftLanguageModes: [.v5]
)

#else
// MARK: - macOS: SwiftUI + SceneKit app (unchanged)

let package = Package(
    name: "VibeView",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "VibeView", targets: ["VibeViewApp"]),
        .executable(name: "vibeview-check", targets: ["MolChecks"]),
        .executable(name: "vibeview-mcp", targets: ["VibeViewMCP"]),
        .library(name: "MolCore", targets: ["MolCore"]),
        .library(name: "MolIO", targets: ["MolIO"]),
    ],
    targets: [
        .target(name: "MolCore", swiftSettings: testable),
        .target(name: "MolIO", dependencies: ["MolCore"], swiftSettings: testable),
        .target(name: "MolBuild", dependencies: ["MolCore"], swiftSettings: testable),
        // Accelerate's current BLAS/LAPACK headers (the classic CBLAS interface is deprecated since macOS 13.3).
        .target(name: "MolAnalysis", dependencies: ["MolCore", "MolIO"],
                swiftSettings: testable + [.unsafeFlags(["-Xcc", "-DACCELERATE_NEW_LAPACK"])]),
        .target(name: "MolRender", dependencies: ["MolCore", "MolAnalysis"], exclude: ["GL"], swiftSettings: testable),
        .target(name: "MolCompute", dependencies: ["MolCore", "MolIO", "MolBuild"], swiftSettings: testable),
        .target(name: "MolCommand", dependencies: ["MolCore", "MolIO"], swiftSettings: testable),
        .executableTarget(
            name: "VibeViewApp",
            dependencies: ["MolCore", "MolIO", "MolBuild", "MolAnalysis", "MolRender", "MolCompute", "MolCommand"]
        ),
        // MCP server (stdio) that AI agents launch; forwards tool calls to the running app's agent socket.
        .executableTarget(name: "VibeViewMCP"),
        // XCTest/Swift Testing are unavailable without full Xcode; checks run as an executable:
        //   swift run vibeview-check [filter]
        .executableTarget(
            name: "MolChecks",
            dependencies: ["MolCore", "MolIO", "MolBuild", "MolAnalysis", "MolRender", "MolCompute", "MolCommand"],
            exclude: ["Linux"],
            resources: [.copy("TestData")]
        ),
    ],
    swiftLanguageModes: [.v5]
)
#endif
