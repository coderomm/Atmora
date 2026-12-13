import AppKit
import SwiftUI

/// The tree's panel (TreePanelController/TreePanelModel): size, height, topper,
/// ornaments, "Surprise me", remove. Opens beside the tree that was clicked.
final class TreePanelModel: ObservableObject {
    @Published var tree: ChristmasTree
    let apply: (ChristmasTree) -> Void
    let remove: (Int) -> Void
    init(tree: ChristmasTree, apply: @escaping (ChristmasTree) -> Void, remove: @escaping (Int) -> Void) {
        self.tree = tree; self.apply = apply; self.remove = remove
    }
    func changed() { apply(tree) }
    func surprise() {
        tree.topper = Int.random(in: -1..<ChristmasTree.toppers.count)
        tree.ornaments = (0..<ChristmasTree.ornamentNames.count).filter { _ in Bool.random() }
        tree.seed = UInt64.random(in: 0...UInt64.max)
        changed()
    }
}

struct TreePanelView: View {
    @ObservedObject var model: TreePanelModel
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Decorate the tree").font(.headline)
            Picker("Size", selection: Binding(get: { model.tree.kind }, set: { model.tree.kind = $0; model.changed() })) {
                ForEach(0..<ChristmasTree.kinds.count, id: \.self) { Text(ChristmasTree.kindNames[$0]).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                Text("Height")
                Slider(value: Binding(get: { model.tree.scale }, set: { model.tree.scale = $0; model.changed() }), in: 0.35...1.0)
            }
            Picker("Topper", selection: Binding(get: { model.tree.topper }, set: { model.tree.topper = $0; model.changed() })) {
                Text("None").tag(-1)
                ForEach(0..<ChristmasTree.toppers.count, id: \.self) { Text(ChristmasTree.topperNames[$0]).tag($0) }
            }
            Text("Ornaments").font(.subheadline)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading) {
                ForEach(0..<ChristmasTree.ornamentNames.count, id: \.self) { k in
                    Toggle(ChristmasTree.ornamentNames[k], isOn: Binding(
                        get: { model.tree.ornaments.contains(k) },
                        set: { on in
                            if on { model.tree.ornaments.append(k) } else { model.tree.ornaments.removeAll { $0 == k } }
                            model.changed()
                        }))
                }
            }
            HStack {
                Button("Surprise me") { model.surprise() }
                Spacer()
                Button("Remove tree", role: .destructive) { model.remove(model.tree.id); close() }
                Button("Done") { close() }.keyboardShortcut(.defaultAction)
            }
            Text("Drag the tree to move it: onto a window or onto the Dock.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 340)
    }
}

final class TreePanelController {
    static let shared = TreePanelController()
    private var panel: NSPanel?
    private var monitor: Any?

    func show(tree: ChristmasTree, at screenPoint: NSPoint, apply: @escaping (ChristmasTree) -> Void, remove: @escaping (Int) -> Void) {
        close()
        let model = TreePanelModel(tree: tree, apply: apply, remove: remove)
        let view = TreePanelView(model: model) { [weak self] in self?.close() }
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let p = NSPanel(contentRect: NSRect(x: screenPoint.x + 20, y: screenPoint.y - size.height / 2, width: size.width, height: size.height),
                        styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        p.title = "Christmas tree"
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        p.contentView = host
        p.isReleasedWhenClosed = false
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(screenPoint) }) {
            var f = p.frame
            f.origin.x = min(max(f.origin.x, screen.visibleFrame.minX), screen.visibleFrame.maxX - f.width)
            f.origin.y = min(max(f.origin.y, screen.visibleFrame.minY), screen.visibleFrame.maxY - f.height)
            p.setFrame(f, display: false)
        }
        p.orderFrontRegardless()
        panel = p
        // A click elsewhere closes it.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] _ in self?.close() }
    }

    func close() {
        panel?.orderOut(nil); panel = nil
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }
}
