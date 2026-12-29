import SwiftUI
import DSHKit

/// 轻量按压缩放微反馈，适配原生深灰圆角卡片内双胶囊。
private struct WatchCardPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Apple Watch 原生系统通知卡片流：深灰圆角卡片 + 数码表冠顺滑翻看 + 每卡 2 枚干净按钮 + 顶部轻量批量条。
struct ApprovalWatchView: View {
    @Bindable var store: WatchApprovalStore
    @State private var confirmApproveAll = false

    private let cardFill = Color(white: 0.11) // #1C1C1E
    private let cardStroke = Color.white.opacity(0.09)
    private let secondaryPillFill = Color(red: 0.173, green: 0.173, blue: 0.18) // #2C2C2E
    private let brandFill = Color(
        red: PocketThemeTokens.brandDark.red,
        green: PocketThemeTokens.brandDark.green,
        blue: PocketThemeTokens.brandDark.blue
    )
    private let brandText = Color(
        red: PocketThemeTokens.brandTextDark.red,
        green: PocketThemeTokens.brandTextDark.green,
        blue: PocketThemeTokens.brandTextDark.blue
    )
    private let rejectRed = Color(red: 0.843, green: 0.0, blue: 0.082) // #D70015 (5.39:1 on white)
    private let rejectBatchText = Color(red: 1.0, green: 0.41, blue: 0.38) // #FF6961
    private let riskOrange = Color(red: 1.0, green: 0.624, blue: 0.039)

    var body: some View {
        Group {
            if store.deck.isAllClear {
                emptyState
            } else {
                cardStream
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog(
            WatchApprovalStore.t(
                "包含高危操作，确认同意全部 \(store.deck.items.count) 项？",
                "Includes high-risk actions. Approve all \(store.deck.items.count)?"
            ),
            isPresented: $confirmApproveAll,
            titleVisibility: .visible
        ) {
            Button(WatchApprovalStore.t("确认同意全部", "Approve All"), role: .destructive) {
                store.approveAll()
            }
            Button(WatchApprovalStore.t("取消", "Cancel"), role: .cancel) {}
        }
    }

    private var cardStream: some View {
        ScrollView {
            LazyVStack(spacing: 10) {
                if store.isDemoMode {
                    HStack {
                        Spacer()
                        Button {
                            store.toggleDemoMode()
                        } label: {
                            Text(WatchApprovalStore.t("退出演示", "Exit Demo"))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(cardFill, in: Capsule())
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(WatchCardPillStyle())
                        Spacer()
                    }
                }

                if let message = store.statusMessage {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(riskOrange)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 6)
                }

                // 1. 待审批卡片区（优先排最上方）
                if !store.deck.items.isEmpty {
                    if store.deck.items.count > 1 {
                        approvalBatchBar
                    }
                    ForEach(store.deck.items) { item in
                        approvalCard(item)
                    }
                }

                // 2. 已完成会话卡片区
                if !store.deck.completed.isEmpty {
                    if store.deck.completed.count > 1 {
                        completedBatchBar
                    }
                    ForEach(store.deck.completed) { item in
                        completedCard(item)
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 2)
            .padding(.bottom, 12)
        }
    }

    private var approvalBatchBar: some View {
        HStack(spacing: 6) {
            Button {
                store.rejectAll()
            } label: {
                Text(WatchApprovalStore.t("拒绝全部", "Reject All"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(rejectBatchText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(rejectRed.opacity(0.24), in: Capsule())
            }
            .buttonStyle(WatchCardPillStyle())

            Button {
                if store.allContainHighRisk() {
                    confirmApproveAll = true
                } else {
                    store.approveAll()
                }
            } label: {
                Text(WatchApprovalStore.t("同意全部", "Approve All"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(brandText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(brandFill.opacity(0.28), in: Capsule())
            }
            .buttonStyle(WatchCardPillStyle())
        }
    }

    private var completedBatchBar: some View {
        HStack(spacing: 6) {
            Button {
                store.dismissAll()
            } label: {
                Text(WatchApprovalStore.t("全部忽略", "Dismiss All"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(secondaryPillFill, in: Capsule())
            }
            .buttonStyle(WatchCardPillStyle())

            Button {
                store.continueAll()
            } label: {
                Text(WatchApprovalStore.t("全部继续 (\(store.deck.completed.count))", "Continue (\(store.deck.completed.count))"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(brandText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(brandFill.opacity(0.28), in: Capsule())
            }
            .buttonStyle(WatchCardPillStyle())
        }
        .padding(.top, store.deck.items.isEmpty ? 0 : 8)
    }

    private func approvalCard(_ item: WatchApprovalItem) -> some View {
        let displayText = item.reason.isEmpty ? item.title : item.reason
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text(item.tool)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(secondaryPillFill, in: Capsule())
                    .lineLimit(1)
                Spacer(minLength: 4)
                if item.risk {
                    HStack(spacing: 2) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text(WatchApprovalStore.t("高危", "Risk"))
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(riskOrange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(riskOrange.opacity(0.24), in: Capsule())
                    .layoutPriority(1)
                }
            }

            if !displayText.isEmpty {
                Text(displayText)
                    .font(.footnote)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 6) {
                Button {
                    store.reject(item)
                } label: {
                    Text(WatchApprovalStore.t("拒绝", "Reject"))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(rejectRed, in: Capsule())
                }
                .buttonStyle(WatchCardPillStyle())

                Button {
                    store.approve(item)
                } label: {
                    Text(WatchApprovalStore.t("同意", "Approve"))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(brandFill, in: Capsule())
                }
                .buttonStyle(WatchCardPillStyle())
            }
        }
        .padding(10)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(cardStroke, lineWidth: 0.75)
        )
    }

    private func completedCard(_ item: WatchCompletedItem) -> some View {
        let titleText = item.title.isEmpty ? WatchApprovalStore.t("会话已完成", "Session Completed") : item.title
        let summaryText = item.summary.isEmpty
            ? WatchApprovalStore.t("点击「继续」让 AI 接着处理", "Tap Continue to keep going")
            : item.summary
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(WatchApprovalStore.t("已完成", "Done"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(brandText)
                Spacer(minLength: 4)
                Text(Self.relativeTime(from: item.at))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Text(titleText)
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(summaryText)
                .font(.caption2)
                .foregroundStyle(Color(white: 0.74))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 6) {
                Button {
                    store.dismissSession(item)
                } label: {
                    Text(WatchApprovalStore.t("忽略", "Dismiss"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(secondaryPillFill, in: Capsule())
                }
                .buttonStyle(WatchCardPillStyle())

                Button {
                    store.continueSession(item)
                } label: {
                    Text(WatchApprovalStore.t("继续", "Continue"))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(brandFill, in: Capsule())
                }
                .buttonStyle(WatchCardPillStyle())
            }
            .padding(.top, 2)
        }
        .padding(10)
        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(cardStroke, lineWidth: 0.75)
        )
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.shield")
                .font(.title3)
                .foregroundStyle(brandText)
            Text(WatchApprovalStore.t("暂无待办", "All Clear"))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            if let message = store.statusMessage {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(riskOrange)
                    .multilineTextAlignment(.center)
            }
            Button {
                store.refresh()
            } label: {
                Text(store.isSyncing ? WatchApprovalStore.t("同步中…", "Syncing…") : WatchApprovalStore.t("刷新", "Refresh"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity)
                    .frame(height: 34)
                    .background(secondaryPillFill, in: Capsule())
            }
            .buttonStyle(WatchCardPillStyle())
            .disabled(store.isSyncing)

            Button {
                store.toggleDemoMode()
            } label: {
                Text(store.isDemoMode ? WatchApprovalStore.t("退出演示", "Exit Demo") : WatchApprovalStore.t("演示模式", "Demo Mode"))
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 12)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
    }

    private static func relativeTime(from ms: Int64) -> String {
        guard ms > 0 else { return WatchApprovalStore.t("刚刚", "now") }
        let deltaSec = max(0, Int(Date().timeIntervalSince1970 - Double(ms) / 1000.0))
        if deltaSec < 60 { return WatchApprovalStore.t("刚刚", "now") }
        let mins = deltaSec / 60
        if mins < 60 { return "\(mins)m" }
        let hours = mins / 60
        if hours < 24 { return "\(hours)h" }
        return "\(hours / 24)d"
    }
}
