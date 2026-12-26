import SwiftUI
import UIKit
struct NativeModePicker: UIViewRepresentable {
    let workspace: Workspace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    func makeCoordinator() -> Coordinator { Coordinator(workspace) }
    func makeUIView(context: Context) -> ModeSegmentedControl {
        let view = ModeSegmentedControl(items: ["Count", "Edit"])
        view.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        view.overrideUserInterfaceStyle = .light
        view.accessibilityLabel = "Count or Edit mode"
        view.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (control: ModeSegmentedControl, _: UITraitCollection) in
            control.updateFont()
        }
        view.updateFont()
        return view
    }
    func updateUIView(_ view: ModeSegmentedControl, context: Context) {
        _ = dynamicTypeSize
        view.updateFont()
        // SwiftUI can reapply its environment after updateUIView. Keep the
        // control and its individual accessibility elements in agreement.
        let enabled = context.environment.isEnabled && workspace.canEditCount
        view.isEnabled = enabled
        for index in 0..<view.numberOfSegments where view.isEnabledForSegment(at: index) != enabled {
            view.setEnabled(enabled, forSegmentAt: index)
        }
        // Disabling an individual segment clears selection on UIKit.
        view.selectedSegmentIndex = workspace.mode == .count ? 0 : 1
        // UIKit applies its own disabled-state dimming to fill and type.
        view.selectedSegmentTintColor = UIColor(Design.navy)
        // The native track alone loses contrast over dark photographs.
        view.backgroundColor = UIColor(Design.tint)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ModeSegmentedControl, context: Context) -> CGSize? { uiView.intrinsicContentSize }
    @MainActor final class Coordinator: NSObject {
        let workspace: Workspace
        init(_ workspace: Workspace) { self.workspace = workspace }
        @objc func changed(_ sender: UISegmentedControl) { workspace.changeMode(sender.selectedSegmentIndex == 0 ? .count : .edit) }
    }
}

/// UIKit owns the content-size traits, including changes after this view is made.
@MainActor final class ModeSegmentedControl: UISegmentedControl {
    private(set) var titleFont = UIFont.systemFont(ofSize: 14, weight: .semibold)
    func updateFont() {
        let base = UIFont(name: "IBMPlexSans-SemiBold", size: 14) ?? UIFont.systemFont(ofSize: 14, weight: .semibold)
        titleFont = UIFontMetrics(forTextStyle: .body).scaledFont(for: base, compatibleWith: traitCollection)
        let colors: [(UIControl.State, UIColor)] = [
            (.normal, UIColor(Design.ink)), (.selected, .white),
            (.disabled, UIColor(Design.ink)), ([.selected, .disabled], .white)
        ]
        for (state, color) in colors {
            setTitleTextAttributes([.font: titleFont, .foregroundColor: color], for: state)
        }
        invalidateIntrinsicContentSize()
    }
    override var intrinsicContentSize: CGSize {
        let widest = ["Count", "Edit"].map { ($0 as NSString).size(withAttributes: [.font: titleFont]).width }.max() ?? 0
        return CGSize(width: max(140, ceil(widest * 2 + 40)), height: max(44, ceil(titleFont.lineHeight + 20)))
    }
}
