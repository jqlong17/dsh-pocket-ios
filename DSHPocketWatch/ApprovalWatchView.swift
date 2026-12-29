import SwiftUI
import DSHKit

/// 轻量按压缩放反馈，去除 watchOS 默认按钮的灰框与高耸边距。
private struct WatchCapsuleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 极简审批单页：「顶/底锚定 + 中间独立滚动文本区」三段锁死布局，按钮坐标永不跳动。
struct ApprovalWatchView: View {
    @Bindable var store: WatchApprovalStore
    @State private var confirmApproveAll = false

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
    private let darkPillFill = Color(white: 0.16)
    private let rejectRed = Color(red: 1.0, green: 0.23, blue: 0.19)
    private let rejectBatchText = Color(red: 1.0, green: 0.41, blue: 0.38)
    private let riskOrange = Color(red: 1.0, green: 0.624, blue: 0.039)

    var body: some View {
        Group {
            if let item = store.deck.current {
                approvalLayout(for: item)
            } else if store.isDemoMode && store.demoCompletionPending {
                demoCompletionCard
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .confirmationDialog(
            WatchApprovalStore.t(
                "包含高危操作，确认同意全部 \(store.deck.count) 项？",
                "Includes high-risk actions. Approve all \(store.deck.count)?"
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

    private func approvalLayout(for item: WatchApprovalItem) -> some View {
        let displayText = item.reason.isEmpty ? item.title : item.reason
        return VStack(spacing: 5) {
            // Zone 1 · 顶部固定 Header（永不移动）
            HStack(spacing: 5) {
                if store.isDemoMode {
                    Button {
                        store.toggleDemoMode()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(WatchApprovalStore.t("退出演示", "Exit Demo"))
                }
                Text(store.deck.positionDisplay)
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
                Text(item.tool)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(darkPillFill, in: Capsule())
                    .lineLimit(1)
                Spacer(minLength: 2)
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
            .frame(height: 22)

            // Zone 2 · 中部弹性独立滚动文本区（吸纳一切长短差异，绝不顶动下方按钮）
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 4) {
                    if let message = store.statusMessage {
                        Text(message)
                            .font(.caption2)
                            .foregroundStyle(riskOrange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !displayText.isEmpty {
                        Text(displayText)
                            .font(.footnote)
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .id(item.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // Zone 3 · 底部锁死操作区（肌肉记忆锁死，永不被挤出屏）
            VStack(spacing: 5) {
                HStack(spacing: 8) {
                    Button {
                        store.rejectCurrent()
                    } label: {
                        Text(WatchApprovalStore.t("拒绝", "Reject"))
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(rejectRed, in: Capsule())
                    }
                    .buttonStyle(WatchCapsuleButtonStyle())

                    Button {
                        store.approveCurrent()
                    } label: {
                        Text(WatchApprovalStore.t("同意", "Approve"))
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(brandFill, in: Capsule())
                    }
                    .buttonStyle(WatchCapsuleButtonStyle())
                }

                if store.deck.count > 1 {
                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(height: 0.5)

                    Button {
                        store.nextItem()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.right")
                            Text(WatchApprovalStore.t("下一个", "Next"))
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(darkPillFill, in: Capsule())
                    }
                    .buttonStyle(WatchCapsuleButtonStyle())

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
                                .frame(height: 28)
                                .background(rejectRed.opacity(0.24), in: Capsule())
                        }
                        .buttonStyle(WatchCapsuleButtonStyle())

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
                                .frame(height: 28)
                                .background(brandFill.opacity(0.28), in: Capsule())
                        }
                        .buttonStyle(WatchCapsuleButtonStyle())
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    private var demoCompletionCard: some View {
        VStack(spacing: 6) {
            HStack(spacing: 5) {
                Button {
                    store.toggleDemoMode()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(WatchApprovalStore.t("退出演示", "Exit Demo"))
                Text(WatchApprovalStore.t("演示", "Demo"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(darkPillFill, in: Capsule())
                Spacer(minLength: 2)
            }
            .frame(height: 22)

            Spacer(minLength: 0)

            VStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(brandText)
                Text(store.demoSentContinue
                     ? WatchApprovalStore.t("已发送「继续」", "Sent \"Continue\"")
                     : WatchApprovalStore.t("会话已完成", "Session Completed"))
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                Text(WatchApprovalStore.t("点击「继续」自动发送「继续」", "Tap Continue to automatically send \"Continue\""))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(.horizontal, 4)

            Spacer(minLength: 0)

            VStack(spacing: 4) {
                Button {
                    store.sendDemoContinue()
                } label: {
                    Text(store.demoSentContinue
                         ? WatchApprovalStore.t("已发送", "Sent")
                         : WatchApprovalStore.t("继续", "Continue"))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background(brandFill.opacity(store.demoSentContinue ? 0.55 : 1.0), in: Capsule())
                }
                .buttonStyle(WatchCapsuleButtonStyle())
                .disabled(store.demoSentContinue)

                Button {
                    store.toggleDemoMode()
                } label: {
                    Text(WatchApprovalStore.t("退出演示", "Exit Demo"))
                        .font(.caption2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.shield")
                .font(.title3)
                .foregroundStyle(brandText)
            Text(WatchApprovalStore.t("暂无待审批", "No Pending Approvals"))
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
                    .background(darkPillFill, in: Capsule())
            }
            .buttonStyle(WatchCapsuleButtonStyle())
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
}
