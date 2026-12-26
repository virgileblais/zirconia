import ProjectDescription

let applePlatforms: Destinations = [.mac, .iPhone, .iPad]
let deployment: DeploymentTargets = .multiplatform(iOS: "26.0", macOS: "26.0")

let engine = Target.foreignBuild(
    name: "ZirconiaEngine",
    destinations: applePlatforms,
    script: "bash scripts/engine.sh",
    inputs: [
        .file("scripts/engine.sh"), .file("scripts/cargo.sh"), .file("rust-toolchain.toml"), .file("Cargo.lock"),
        .file("Cargo.toml"),
        .file("crates/zirconia-engine/Cargo.toml"), .folder("crates/zirconia-engine/include"),
        .folder("crates/zirconia-engine/src"),
    ],
    output: .xcframework(path: "build/ZirconiaEngine.xcframework", linking: .static)
)

func module(_ name: String, dependencies: [TargetDependency] = []) -> Target {
    .target(
        name: name, destinations: applePlatforms, product: .staticLibrary,
        bundleId: "com.virgileblais.\(name)", deploymentTargets: deployment,
        infoPlist: nil, sources: ["packages/\(name)/*.swift"], dependencies: dependencies
    )
}

let shared = module("ZirconiaShared")
let core = module("ZirconiaCore", dependencies: [.target(shared), .target(engine)])
let editor = module("ZirconiaEditor", dependencies: [.target(shared), .target(core)])
let storage = module("ZirconiaStorage", dependencies: [.target(shared), .target(core)])

let appDependencies: [TargetDependency] = [
    .target(shared), .target(core), .target(editor), .target(storage),
    .sdk(name: "sqlite3", type: .library, status: .required),
]

let sharedTests = Target.target(
    name: "ZirconiaSharedTests", destinations: applePlatforms, product: .unitTests,
    bundleId: "com.virgileblais.Zirconia.SharedTests", deploymentTargets: deployment,
    sources: ["tests/Shared/*.swift"], dependencies: appDependencies
)

let mac = Target.target(
    name: "ZirconiaMac", destinations: .macOS, product: .app, productName: "Zirconia",
    bundleId: "com.virgileblais.Zirconia", deploymentTargets: .macOS("26.0"),
    infoPlist: .file(path: "apps/macOS/Info.plist"),
    sources: ["apps/macOS/*.swift", "apps/Shared/*.swift"],
    scripts: [
        .post(
            script: """
                set -eu
                make build/Zirconia.icns
                destination="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
                mkdir -p "$destination"
                ditto Resources "$destination"
                gzip -dc Vendor/Mermaid/mermaid.min.js.gz > "$destination/mermaid.min.js"
                icon=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' apps/macOS/Info.plist)
                cp build/Zirconia.icns "$destination/$icon"
                """,
            name: "Bundle artwork and offline preview resources", basedOnDependencyAnalysis: false
        )
    ],
    dependencies: appDependencies,
    settings: .settings(base: ["CODE_SIGN_IDENTITY": "-", "ONLY_ACTIVE_ARCH": "YES"])
)

let mobile = Target.target(
    name: "ZirconiaIOS", destinations: [.iPhone, .iPad], product: .app, productName: "Zirconia",
    bundleId: "com.virgileblais.Zirconia.ios", deploymentTargets: .iOS("26.0"),
    infoPlist: .extendingDefault(with: [
        "CFBundleDisplayName": "Zirconia",
        "CFBundleShortVersionString": "4.3.0", "CFBundleVersion": "40300",
        "UILaunchScreen": [:],
        "UIApplicationShortcutItems": [
            [
                "UIApplicationShortcutItemType": "com.virgileblais.Zirconia.ios.newNote",
                "UIApplicationShortcutItemTitle": "New Note",
                "UIApplicationShortcutItemIconType": "UIApplicationShortcutIconTypeCompose",
            ],
            [
                "UIApplicationShortcutItemType": "com.virgileblais.Zirconia.ios.quickOpen",
                "UIApplicationShortcutItemTitle": "Quick Open",
                "UIApplicationShortcutItemIconType": "UIApplicationShortcutIconTypeSearch",
            ],
        ],
        "UIApplicationSceneManifest": ["UIApplicationSupportsMultipleScenes": true],
        "UIFileSharingEnabled": true, "LSSupportsOpeningDocumentsInPlace": true,
        "UISupportsDocumentBrowser": false,
        "UISupportedInterfaceOrientations": [
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight",
        ],
        "UISupportedInterfaceOrientations~ipad": [
            "UIInterfaceOrientationPortrait",
            "UIInterfaceOrientationPortraitUpsideDown", "UIInterfaceOrientationLandscapeLeft",
            "UIInterfaceOrientationLandscapeRight",
        ],
        "CFBundleDocumentTypes": [
            [
                "CFBundleTypeName": "Markdown and text", "CFBundleTypeRole": "Editor", "LSHandlerRank": "Alternate",
                "LSItemContentTypes": ["net.daringfireball.markdown", "public.text", "public.source-code"],
            ],
            [
                "CFBundleTypeName": "Notebook", "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Alternate",
                "LSItemContentTypes": ["public.folder"],
            ],
            [
                "CFBundleTypeName": "Attachment", "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Alternate",
                "LSItemContentTypes": [
                    "com.adobe.pdf", "public.image", "public.movie", "public.audio", "public.3d-content",
                ],
            ],
        ],
        "UTExportedTypeDeclarations": [
            [
                "UTTypeIdentifier": "com.virgileblais.zirconia.selection",
                "UTTypeDescription": "Zirconia selection",
                "UTTypeConformsTo": ["public.data"],
            ]
        ],
        "UTImportedTypeDeclarations": [
            [
                "UTTypeIdentifier": "net.daringfireball.markdown", "UTTypeDescription": "Markdown document",
                "UTTypeConformsTo": ["public.plain-text"],
                "UTTypeTagSpecification": [
                    "public.filename-extension": ["md", "markdown", "mdown", "mdx"],
                    "public.mime-type": "text/markdown",
                ],
            ]
        ],
    ]),
    sources: ["apps/iOS/**/*.swift", "apps/Shared/*.swift"],
    resources: ["apps/iOS/Assets.xcassets", "apps/iOS/InvalidAction.wav", .folderReference(path: "apps/iOS/Starter")],
    scripts: [
        .post(
            script: """
                set -eu
                destination="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
                ditto Resources "$destination"
                gzip -dc Vendor/Mermaid/mermaid.min.js.gz > "$destination/mermaid.min.js"
                """, name: "Bundle offline preview resources", basedOnDependencyAnalysis: false)
    ],
    dependencies: appDependencies,
    settings: .settings(base: [
        "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
        "PRODUCT_MODULE_NAME": "ZirconiaIOS",
        "TARGETED_DEVICE_FAMILY": "1,2",
    ])
)

// Run responder-chain checks inside the real app. The UI runner is a
// separate process and cannot inspect UIKit's registered key commands.
let inputTests = Target.target(
    name: "ZirconiaInputTests", destinations: [.iPhone, .iPad], product: .unitTests,
    bundleId: "com.virgileblais.Zirconia.InputTests", deploymentTargets: .iOS("26.0"),
    sources: ["tests/iOS/*.swift"], dependencies: [.target(mobile)]
)

let journeys = Target.target(
    name: "ZirconiaUITests", destinations: [.iPhone, .iPad], product: .uiTests,
    bundleId: "com.virgileblais.Zirconia.UITests", deploymentTargets: .iOS("26.0"),
    sources: ["tests/iOSUI/*.swift"], dependencies: [.target(mobile)],
    settings: .settings(base: ["TEST_TARGET_NAME": "ZirconiaIOS"])
)

let project = Project(
    name: "Zirconia",
    settings: .settings(base: [
        "SWIFT_VERSION": "5.0",
        // scripts/engine.sh produces the simulator ABI for this host.
        "ONLY_ACTIVE_ARCH[sdk=iphonesimulator*]": "YES",
        "OTHER_SWIFT_FLAGS": "$(inherited) -package-name Zirconia",
        // Static Swift libraries can build without an app to unpack the
        // XCFramework. Import the bridge straight from the Rust workspace.
        "SWIFT_INCLUDE_PATHS": "$(inherited) \"$(SRCROOT)/crates/zirconia-engine/include\"",
        "ENABLE_USER_SCRIPT_SANDBOXING": "NO",
    ]),
    targets: [engine, shared, core, editor, storage, sharedTests, mac, mobile, inputTests, journeys],
    schemes: [
        .scheme(
            name: "MobileTests",
            buildAction: .buildAction(targets: ["ZirconiaIOS", "ZirconiaInputTests", "ZirconiaUITests"]),
            testAction: .targets(
                ["ZirconiaInputTests", "ZirconiaUITests"],
                arguments: .arguments(environmentVariables: [
                    "ZIRCONIA_TEST_NOTEBOOK": "58FB1148-E1B7-487E-9A62-5390C29AB99D"
                ])
            )),
        .scheme(
            name: "SharedTests", buildAction: .buildAction(targets: ["ZirconiaSharedTests"]),
            testAction: .targets(["ZirconiaSharedTests"])),
    ],
    additionalFiles: ["Resources/**", "Artwork/**", "crates/zirconia-engine/src/**", "scripts/**"],
    resourceSynthesizers: []
)
