import SwiftUI

struct DotOpacityMenu: View {
    let workspace: Workspace

    var body: some View {
        Menu("Dot Opacity") {
            Picker("Dot Opacity", selection: Binding(get: { workspace.dotVisibility }, set: workspace.setDotVisibility)) {
                ForEach(Workspace.DotVisibility.allCases, id: \.self) { state in
                    Text(state == .faded ? "Faded (40%)" : state.rawValue).tag(state)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .disabled(workspace.total == 0 || workspace.busy || workspace.clearing || workspace.exportShown)
    }
}
