import EarthCore
import SwiftUI

/// External apps approved to connect to Earth Wallet via `earthwallet://v1/...`.
///
/// Approved apps can automatically refresh read-only identity and shielded
/// balances without showing the approval sheet again, while every transaction
/// still requires explicit confirmation inside Earth Wallet.
struct ConnectionsScreen: View {
    @Environment(\.earth) private var theme
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var bridge = WalletLinkBridge.shared
    @State private var syncingID: String?

    var body: some View {
        NavigationStack {
            Group {
                if bridge.connections.isEmpty {
                    emptyState
                } else {
                    listContent
                }
            }
            .navigationTitle("Connections")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .background(theme.colors.bgPrimary)
            .scrollContentBackground(.hidden)
        }
    }

    private var emptyState: some View {
        ScrollView {
            VStack(spacing: 0) {
                Spacer().frame(height: theme.space.x48)
                Image(systemName: "link")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(theme.colors.textTertiary)
                    .frame(width: 72, height: 72)
                    .background(theme.colors.bgTertiary, in: .circle)
                Spacer().frame(height: theme.space.x16)
                Text("No connected apps")
                    .font(EarthType.header6).fontWeight(.semibold)
                    .foregroundStyle(theme.colors.textPrimary)
                Text("Apps you approve appear here. Approved apps can refresh your shielded balances automatically; transactions always require your approval.")
                    .font(EarthType.body)
                    .foregroundStyle(theme.colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.top, theme.space.x8)
            }
            .padding(.horizontal, theme.space.gutter)
            .frame(maxWidth: .infinity)
        }
    }

    private var listContent: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(bridge.connections.enumerated()), id: \.element.id) { index, app in
                        if index > 0 {
                            EarthDivider().padding(.horizontal, theme.space.gutter)
                        }
                        connectionRow(app)
                    }
                }
                .padding(.vertical, theme.space.x8)
            }

            if bridge.connections.count > 1 {
                EarthButton(title: "Disconnect all", role: .secondary) {
                    bridge.disconnectAll()
                }
                .padding(.horizontal, theme.space.gutter)
                .padding(.vertical, theme.space.x20)
            }
        }
    }

    private func connectionRow(_ app: WalletLinkBridge.ConnectedApp) -> some View {
        VStack(alignment: .leading, spacing: theme.space.x12) {
            HStack(spacing: theme.space.x12) {
                Image(systemName: "app.connected.to.app.below.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(theme.colors.accentInk)
                    .frame(width: 36, height: 36)
                    .background(theme.colors.accentTint, in: .circle)

                VStack(alignment: .leading, spacing: 2) {
                    Text(app.appName)
                        .font(EarthType.body).fontWeight(.semibold)
                        .foregroundStyle(theme.colors.textPrimary)
                    Text("\(app.scheme):// · \(syncSubtitle(app))")
                        .font(EarthType.bodySmall)
                        .foregroundStyle(theme.colors.textTertiary)
                }

                Spacer()
            }

            HStack(spacing: theme.space.x8) {
                Button {
                    syncApp(app)
                } label: {
                    HStack(spacing: 6) {
                        if syncingID == app.id {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        Text(syncingID == app.id ? "Syncing…" : "Sync balances")
                            .font(EarthType.bodySmall).fontWeight(.semibold)
                    }
                    .foregroundStyle(theme.colors.textPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(theme.colors.bgSecondary, in: .capsule)
                }
                .buttonStyle(.plain)
                .disabled(syncingID != nil)

                Button {
                    bridge.disconnect(id: app.id)
                } label: {
                    Text("Disconnect")
                        .font(EarthType.bodySmall).fontWeight(.semibold)
                        .foregroundStyle(theme.colors.textError)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(theme.colors.warnTint, in: .capsule)
                }
                .buttonStyle(.plain)

                Spacer()
            }
        }
        .padding(.horizontal, theme.space.gutter)
        .padding(.vertical, theme.space.x16)
    }

    private func syncApp(_ app: WalletLinkBridge.ConnectedApp) {
        syncingID = app.id
        Task {
            await model.refresh()
            syncingID = nil
            bridge.pushBalances(to: app, model: model)
        }
    }

    private func syncSubtitle(_ app: WalletLinkBridge.ConnectedApp) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        let date = app.lastSyncedAt ?? app.connectedAt
        return "Synced \(formatter.localizedString(for: date, relativeTo: Date()))"
    }
}
