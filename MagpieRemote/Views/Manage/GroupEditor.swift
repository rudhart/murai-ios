import SwiftUI

/// `recordID` nil creates a new group.
struct GroupEditor: View {
    @ObservedObject var store: ManageStore
    let recordID: String?
    var body: some View { EmptyView() }
}

struct GroupHistoryView: View {
    @ObservedObject var store: ManageStore
    let recordID: String
    var body: some View { EmptyView() }
}
