import SakuraCordModels
import SwiftUI

/// Pending requests with their buttons always in view; a Mac shows them under the pointer.
struct PadFriendRequests: View {
    let model: AppModel
    let sections: [MemberSection]
    let open: (Member) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(sections) { section in
                    Text("\(section.title) — \(section.totalCount)")
                        .font(.interface(.subheadline).weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.top, InterfaceScale.metric(12))
                        .padding(.bottom, InterfaceScale.metric(4))
                        .accessibilityAddTraits(.isHeader)
                    ForEach(section.members) { member in
                        if let row = model.friends.row(for: member.id) {
                            requestRow(member, row: row)
                        }
                    }
                }
            }
            .padding(.horizontal, InterfaceScale.metric(16))
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
    }

    private func requestRow(_ member: Member, row: FriendRow) -> some View {
        HStack(spacing: InterfaceScale.metric(12)) {
            Button { open(member) } label: {
                HStack(spacing: InterfaceScale.metric(12)) {
                    AvatarView(name: row.name, url: row.user.avatarURL, size: InterfaceScale.metric(40))
                    VStack(alignment: .leading, spacing: InterfaceScale.metric(2)) {
                        Text(row.name)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                        if let detail = member.activityText {
                            Text(detail)
                                .font(.interface(.subheadline))
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            FriendRowControls(model: model, row: row)
        }
        .padding(.vertical, InterfaceScale.metric(8))
    }
}
