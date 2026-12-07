import AppKit
import SwiftUI
import XCTest
@testable import ReArc

/// `.darniMenuSurface()` replaced three hand-written copies (consistency's
/// should, review of aac560107..381302a90): Darni's menus, Little Darni's
/// space picker and the capture menu. The look must not change, so each is
/// drawn both ways, off screen (`ImageRenderer`), and the pixels compared.
@MainActor
final class DarniMenuSurfaceTests: XCTestCase {

    /// What some rows look like inside the panel: text and a chip.
    private struct Rows: View {
        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text("Save to Library").font(.system(size: 13))
                RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08)).frame(height: 26)
                Text("New Easel").font(.system(size: 13))
            }
            .padding(6)
            .frame(width: 200, height: 120, alignment: .topLeading)
        }
    }

    /// `DarniMenuList` before the modifier.
    private struct OldMenuList: View {
        @Environment(\.colorScheme) private var colorScheme
        var body: some View {
            let dark = colorScheme == .dark
            let shape = RoundedRectangle(cornerRadius: DarniMenuMetrics.cornerRadius, style: .continuous)
            let surface = dark ? Color(red: 0.16, green: 0.16, blue: 0.18) : Color(red: 0.985, green: 0.985, blue: 0.995)
            Rows()
                .background {
                    shape.fill(.regularMaterial)
                        .overlay(shape.fill(surface.opacity(0.9)))
                }
                .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5))
                .clipShape(shape)
        }
    }

    /// Little Darni's space picker before the modifier: its shadow in the background.
    private struct OldPicker: View {
        @Environment(\.colorScheme) private var colorScheme
        var body: some View {
            let dark = colorScheme == .dark
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            let surface = dark ? Color(red: 0.16, green: 0.16, blue: 0.18) : Color(red: 0.985, green: 0.985, blue: 0.995)
            Rows()
                .clipShape(shape)
                .background {
                    shape.fill(.regularMaterial)
                        .overlay(shape.fill(surface.opacity(0.9)))
                        .shadow(color: .black.opacity(dark ? 0.5 : 0.22), radius: 16, y: 6)
                }
                .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5))
        }
    }

    private func pixels<V: View>(_ view: V, dark: Bool) throws -> Data {
        let content = view
            .padding(30)
            .background(Color(red: 0.4, green: 0.55, blue: 0.7))
            .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let rep = NSBitmapImageRep(cgImage: image)
        return try XCTUnwrap(rep.bitmapData.map { Data(bytes: $0, count: rep.bytesPerRow * rep.pixelsHigh) })
    }

    private func assertSame(_ old: Data, _ new: Data, _ label: String) {
        XCTAssertEqual(old.count, new.count, label)
        let differing = zip(old, new).filter { abs(Int($0) - Int($1)) > 2 }.count
        XCTAssertLessThanOrEqual(differing, old.count / 1000, "\(label): \(differing) bytes differ")
    }

    func testTheMenuListLooksAsBefore() throws {
        for dark in [false, true] {
            assertSame(try pixels(OldMenuList(), dark: dark), try pixels(Rows().darniMenuSurface(), dark: dark),
                       dark ? "menu, dark" : "menu, light")
        }
    }

    func testTheSpacePickerLooksAsBefore() throws {
        for dark in [false, true] {
            assertSame(try pixels(OldPicker(), dark: dark),
                       try pixels(Rows().darniMenuSurface(cornerRadius: 10, shadow: LittleArcSpacePickerView.shadow), dark: dark),
                       dark ? "picker, dark" : "picker, light")
        }
    }

    func testTheSurfacesTokensAreTheMenusOwn() {
        XCTAssertEqual(DarniMenuSurface.fillOpacity, 0.9)
        XCTAssertEqual(DarniMenuSurface.edgeWidth, 0.5)
        XCTAssertEqual(LittleArcSpacePickerView.shadow, DarniMenuSurface.Shadow(lightOpacity: 0.22, darkOpacity: 0.5, radius: 16, y: 6))
        XCTAssertEqual(CaptureResultMenuView.shadow.radius, 14)
    }

    /// The Send To field's magnifier is in the rows' symbol column, and its
    /// text starts where the row titles do (the space picker's search look).
    func testASearchFieldOverTheRowsLinesUpWithThem() {
        XCTAssertEqual(DarniMenuMetrics.imageColumn, 18)
        XCTAssertEqual(DarniMenuMetrics.imageSpacing, 8)
        XCTAssertEqual(DarniMenuMetrics.titleInset, 34, "8 + 18 + 8, as the rows had before the names")
    }
}
