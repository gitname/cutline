// Object › Make Puzzle… (and the right click): the window that turns a picture or a shape into a jigsaw puzzle
// (Model/Puzzle.swift). The number of pieces, the size of the tabs and Shuffle, with the puzzle drawn over the artwork's
// outline. Making it is one undo step; Cancel changes nothing.
import SwiftUI

/// The Make Puzzle window open on each document (the document's own type stays without it: the Finder's previews compile it).
@Observable
final class PuzzleCenter {
    static let shared = PuzzleCenter()
    var open: Set<ObjectIdentifier> = []
    /// The last choices, while the app is open.
    @ObservationIgnored var settings = PuzzleSettings()
}

extension Document {
    /// Object › Make Puzzle…: opens the window (when a picture or a closed shape is selected).
    func startPuzzle() {
        guard canMakePuzzle else { return }
        PuzzleCenter.shared.open.insert(ObjectIdentifier(self))
    }

    var puzzleWindowOpen: Bool { PuzzleCenter.shared.open.contains(ObjectIdentifier(self)) }
}

/// Opens the window (in the window's `.background`, like the Tiling window's sheet).
struct PuzzleSheet: ViewModifier {
    @Bindable var doc: Document

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { doc.puzzleWindowOpen },
                                           set: { if !$0 { PuzzleCenter.shared.open.remove(ObjectIdentifier(doc)) } })) {
            PuzzleWindow(doc: doc)
        }
    }
}

struct PuzzleWindow: View {
    @Bindable var doc: Document
    @Environment(\.dismiss) private var dismiss
    @AppStorage(LengthUnit.key) private var unit = LengthUnit.mm
    @State private var settings = PuzzleCenter.shared.settings
    @State private var source: PuzzleSource?
    @State private var layout: PuzzleLayout?
    /// The settings `layout` was made with: Make waits for the ones on screen.
    @State private var made: PuzzleSettings?
    @State private var failed = false

    private var ready: Bool { made == settings && layout != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Make Puzzle").font(.headline)
            Text("Cuts the selected image or shape into jigsaw pieces.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                GridRow {
                    Text("Pieces:").gridColumnAlignment(.trailing)
                    PuzzleCountEntry(count: $settings.pieces)
                }
                GridRow {
                    Text("Tab size:")
                    Slider(value: $settings.tab, in: PuzzleSettings.tabRange) { Text("Tab size:") } minimumValueLabel: {
                        Text("Small").font(.caption).foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Text("Large").font(.caption).foregroundStyle(.secondary)
                    }
                    .labelsHidden()
                    .frame(width: 220)
                }
            }
            PuzzlePreview(source: source, layout: layout)
                .frame(height: 260)
                .frame(maxWidth: .infinity)
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    if let layout {
                        Text(summary(layout)).font(.callout).monospacedDigit()
                        if min(layout.cell.width, layout.cell.height).rounded() < PuzzleSettings.smallSide {
                            Text("Pieces this small tear easily.").font(.callout).foregroundStyle(.orange)
                        }
                    } else if failed {
                        Text("The puzzle can’t be made from this shape.").font(.callout).foregroundStyle(.red)
                    }
                }
                Spacer()
                Button("Shuffle") { settings.seed = UInt64.random(in: 1...UInt64(UInt32.max)) }
                    .help("Another set of tabs, with the same number of pieces.")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                Button("Make Puzzle") { make() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ready)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear {
            source = doc.puzzleSource
            #if DEBUG
            DebugHooks.drivePuzzleWindow(settings: $settings, make: { make() }, cancel: { close() })
            #endif
        }
        .task(id: settings) { await work() }
    }

    /// "24 pieces · 32 × 30 mm each"
    private func summary(_ layout: PuzzleLayout) -> String {
        func number(_ mm: Double) -> String {
            unit.show(mm).formatted(.number.precision(.fractionLength(0...(unit == .mm ? 0 : 1))))
        }
        let size = "\(number(layout.cell.width)) × \(number(layout.cell.height)) \(unit.symbol)"
        return String(localized: "\(layout.pieces) pieces, about \(size) each", comment: "Make Puzzle window: how many pieces come out and their size")
    }

    /// Works out the puzzle for the settings on screen, off the main thread; typing or dragging on starts over.
    private func work() async {
        guard let source = source ?? doc.puzzleSource else { return failed = true }
        let settings = settings
        if made != nil { try? await Task.sleep(for: .milliseconds(120)) }
        guard !Task.isCancelled else { return }
        let result = await Task.detached(priority: .userInitiated) {
            Puzzle.make(source.shape, angle: source.angle, settings: settings)
        }.value
        guard !Task.isCancelled else { return }
        layout = result
        made = settings
        failed = result == nil
        #if DEBUG
        if let result { NSLog("CUTLINE_TEST puzzle: %d asked, %d pieces, %d × %d", settings.pieces, result.pieces, result.columns, result.rows) }
        #endif
    }

    private func close() {
        PuzzleCenter.shared.open.remove(ObjectIdentifier(doc))
        dismiss()
    }

    private func make() {
        guard ready, let layout else { return }
        PuzzleCenter.shared.settings = settings
        doc.addPuzzle(layout)
        close()
    }
}

/// The shape and the lines between the pieces.
private struct PuzzlePreview: View {
    let source: PuzzleSource?
    let layout: PuzzleLayout?

    var body: some View {
        Canvas { ctx, size in
            guard let shape = source?.shape else { return }
            let box = shape.boundingBoxOfPath
            guard box.width > 0, box.height > 0 else { return }
            let scale = min((size.width - 16) / box.width, (size.height - 16) / box.height)
            let toView = CGAffineTransform(translationX: -box.midX, y: -box.midY)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: size.width / 2, y: size.height / 2))
            let outline = Path(shape).applying(toView)
            ctx.fill(outline, with: .color(.white), style: FillStyle(eoFill: true))
            if let layout { ctx.stroke(Path(layout.seams).applying(toView), with: .color(.accentColor), lineWidth: 1) }
            ctx.stroke(outline, with: .color(.black.opacity(0.7)), lineWidth: 1)
        }
        .background(Color.gray.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel(Text("Preview of the pieces"))
    }
}

/// The number of pieces, typed or with the arrows. A number out of range counts only once it is in it.
private struct PuzzleCountEntry: View {
    @Binding var count: Int
    @State private var text = ""

    private var value: Binding<Double> {
        Binding(get: { Double(count) }, set: { set($0) })
    }

    private func set(_ v: Double) {
        guard v.isFinite else { return }
        let range = PuzzleSettings.pieceRange
        count = Int(min(max(v.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
    }

    var body: some View {
        TextField("", text: $text)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 72)
            .stepperArrows(value, step: 1)
            .help("From \(PuzzleSettings.pieceRange.lowerBound) to \(PuzzleSettings.pieceRange.upperBound) pieces.")
            .onAppear { text = String(count) }
            .onChange(of: text) { _, typed in
                if let v = StepperArrows.number(typed), Int(v.rounded()) != count { set(v) }
            }
            .onChange(of: count) { _, new in
                // "1" on the way to "12" stays as typed.
                guard let v = StepperArrows.number(text) else { return text = String(new) }
                if v >= Double(PuzzleSettings.pieceRange.lowerBound), Int(v.rounded()) != new { text = String(new) }
            }
    }
}
