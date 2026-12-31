import SwiftUI

/// The page of KALA Archive: the footage library without an open project. The panel of the Media tab does the work, and what it shows lives on in `Footage`.
struct ArchiveHome: View {
    @Bindable var footage = Footage.shared

    var body: some View {
        FootagePanel(editor: nil, footage: footage) { EmptyView() }
            .sheet(item: $footage.tidying) { TidyView(editor: nil, footage: footage, request: $0) }
    }
}
