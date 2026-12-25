import AppKit
import CoreGraphics
import FlowUI
import SwiftUI
import XCTest
@testable import HippoApp
@testable import HippoCore

@MainActor
final class UISnapshotTests: XCTestCase {

    /// Renders a SwiftUI view into a CGImage via `NSHostingView` with an explicit Light/Dark `NSAppearance`
    /// so AppKit-backed controls (`TextField`, `Menu`, `Toggle`, `.dropDestination`, `ScrollView`) render authentically.
    private func render<V: View>(
        _ view: V,
        size: CGSize,
        scheme: ColorScheme,
        motion: AppearanceMotion = .off
    ) -> (image: CGImage, meanLuminance: Double)? {
        _ = NSApplication.shared
        var appearance = AppearanceSettings()
        appearance.colorScheme = (scheme == .dark) ? .dark : .light
        appearance.glass = .solid
        appearance.background = .subtle
        appearance.motion = motion

        let wrapped = view
            .frame(width: size.width, height: size.height)
            .background(scheme == .dark ? Color(red: 0.085, green: 0.088, blue: 0.105) : Color(red: 0.962, green: 0.964, blue: 0.976))
            .flowThemed(appearance)
            .environment(\.colorScheme, scheme)

        let host = NSHostingView(rootView: wrapped)
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()

        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let cgImage = rep.cgImage else { return nil }
        let lum = Self.meanLuminance(of: cgImage)
        return (cgImage, lum)
    }

    private static func meanLuminance(of image: CGImage) -> Double {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return 0 }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &bytes,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sum: Double = 0
        let step = max(1, (w * h) / 4000)
        var samples = 0
        var i = 0
        while i < w * h {
            let base = i * 4
            let r = Double(bytes[base]) / 255.0
            let g = Double(bytes[base + 1]) / 255.0
            let b = Double(bytes[base + 2]) / 255.0
            sum += 0.2126 * r + 0.7152 * g + 0.0722 * b
            samples += 1
            i += step
        }
        return samples > 0 ? sum / Double(samples) : 0
    }

    func testFlowThemeMotionModesAndAccessibilityOverrides() {
        var s = AppearanceSettings()

        s.motion = .fluid
        let fluid = FlowTheme(settings: s, reduceTransparency: false, reduceMotion: false)
        XCTAssertNotNil(fluid.animation(), "Fluid motion should supply animations")

        s.motion = .reduced
        let reduced = FlowTheme(settings: s, reduceTransparency: false, reduceMotion: false)
        XCTAssertNotNil(reduced.animation(), "Reduced motion should supply gentle short transition")

        s.motion = .off
        let off = FlowTheme(settings: s, reduceTransparency: false, reduceMotion: false)
        XCTAssertNil(off.animation(), "Off motion must disable animations completely")

        s.motion = .fluid
        s.glass = .clear
        let accessible = FlowTheme(settings: s, reduceTransparency: true, reduceMotion: true)
        XCTAssertEqual(accessible.glass, .solid, "System Reduce Transparency must override glass to solid")
        XCTAssertEqual(accessible.motion, .off, "System Reduce Motion must disable animations")
        XCTAssertNil(accessible.animation())
    }

    func testFlowUIComponentsAndMascotSnapshotLightAndDark() {
        let showcase = VStack(alignment: .leading, spacing: 16) {
            PageHeader(title: "FlowUI Test", subtitle: "Light & Dark Snapshot", symbol: "sparkles")
            HStack(spacing: 16) {
                HippoMascotView(pose: .welcome, size: 64)
                HippoMascotView(pose: .searching, size: 64)
                HippoMascotView(pose: .reading, size: 64)
            }
            FlowGroup("Steuerung") {
                FlowSegmented(
                    selection: .constant(AppearanceMotion.fluid),
                    options: [
                        FlowOption(.fluid, "Flüssig"),
                        FlowOption(.reduced, "Reduziert"),
                        FlowOption(.off, "Aus"),
                    ]
                )
                .flowRow("Bewegung")
                FlowPicker(
                    selection: .constant("a"),
                    options: [FlowOption("a", "Option A"), FlowOption("b", "Option B")]
                )
                .flowRow("Auswahl")
            }
            FlowChoiceCards(
                selection: .constant(0),
                choices: [
                    FlowChoice(0, "Endpunkt", caption: "Lokal", symbol: "server.rack"),
                    FlowChoice(1, "Apple Intelligence", caption: "Auf dem Mac", symbol: "apple.logo"),
                ]
            )
            HStack(spacing: 8) {
                Badge(text: "Aktiv", style: .accent)
                Badge(text: "Bereit", style: .positive)
                Badge(text: "Hinweis", style: .caution)
            }
        }
        .padding(20)

        let size = CGSize(width: 720, height: 520)
        let light = render(showcase, size: size, scheme: .light)
        let dark = render(showcase, size: size, scheme: .dark)
        XCTAssertNotNil(light, "Light snapshot must render")
        XCTAssertNotNil(dark, "Dark snapshot must render")
        if let light, let dark {
            XCTAssertGreaterThanOrEqual(light.image.width, Int(size.width))
            XCTAssertGreaterThanOrEqual(light.image.height, Int(size.height))
            XCTAssertEqual(light.image.width, dark.image.width)
            XCTAssertEqual(light.image.height, dark.image.height)
            XCTAssertGreaterThan(light.meanLuminance, dark.meanLuminance + 0.3,
                                 "Light mode snapshot (\(light.meanLuminance)) should be distinctly brighter than Dark mode (\(dark.meanLuminance))")
        }
    }

    func testCoreHippoViewsRenderCleanlyInLightAndDarkMode() {
        let vm = AppViewModel()
        let views: [(String, AnyView, CGSize)] = [
            ("AskView", AnyView(AskView(vm: vm)), CGSize(width: 820, height: 600)),
            ("CreateView", AnyView(CreateView(vm: vm)), CGSize(width: 820, height: 640)),
            ("SetupAssistantView", AnyView(SetupAssistantView(vm: vm)), CGSize(width: 740, height: 610)),
            ("LibraryView", AnyView(LibraryView(vm: vm)), CGSize(width: 820, height: 600)),
            ("LibrarySidebar", AnyView(LibrarySidebar(vm: vm)), CGSize(width: 260, height: 620)),
            ("AppearancePage", AnyView(AppearancePage(vm: vm)), CGSize(width: 760, height: 620)),
            ("GeneralPage", AnyView(GeneralPage(vm: vm)), CGSize(width: 760, height: 560)),
            ("AnswersPage", AnyView(AnswersPage(vm: vm)), CGSize(width: 760, height: 620)),
            ("EnergyPage", AnyView(EnergyPage(vm: vm)), CGSize(width: 760, height: 620)),
            ("IndexingPage", AnyView(IndexingPage(vm: vm)), CGSize(width: 760, height: 560)),
            ("SearchPage", AnyView(SearchPage(vm: vm)), CGSize(width: 760, height: 680)),
            ("SessionsDrawer", AnyView(SessionsDrawer(vm: vm)), CGSize(width: 280, height: 560)),
            ("ModelsPage", AnyView(ModelsPage(vm: vm)), CGSize(width: 760, height: 620)),
            ("MenuBarContent", AnyView(MenuBarContent(vm: vm)), CGSize(width: 344, height: 480)),
        ]

        for (name, view, size) in views {
            let light = render(view, size: size, scheme: .light)
            let dark = render(view, size: size, scheme: .dark)
            XCTAssertNotNil(light, "\(name) failed to render in Light mode")
            XCTAssertNotNil(dark, "\(name) failed to render in Dark mode")
            if let light, let dark {
                XCTAssertGreaterThan(light.meanLuminance, dark.meanLuminance + 0.25,
                                     "\(name) Light/Dark contrast check failed (L=\(light.meanLuminance), D=\(dark.meanLuminance))")
            }
        }
    }
}
