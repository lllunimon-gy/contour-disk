// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Contour",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [.library(name: "Contour", targets: ["Contour", "ContourObjC"]),
               .executable(name: "contour-tool", targets: ["ContourTool"])],
    targets: [

        .target(name: "ContourObjC", publicHeadersPath: "include"),
        .target(name: "Contour", dependencies: ["ContourObjC"],
                resources: [.copy("PrivacyInfo.xcprivacy")]),

        .executableTarget(name: "ContourTool", dependencies: ["Contour"]),
        .testTarget(name: "ContourTests", dependencies: ["Contour"])
    ]
)
