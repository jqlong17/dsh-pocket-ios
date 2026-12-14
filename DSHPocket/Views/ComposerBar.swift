// ComposerBar

import SwiftUI

/// 对话页底部输入栏：引用条、草稿图、加号菜单、输入框、发送按钮。
///
/// 为什么单独成文件：这三块（引用/草稿图/输入行）只依赖 model 的草稿状态与两个
/// 「选择器是否展开」的开关，从 740 行的 ConversationView 里拆出来后，
/// 改输入区不必读整套滚动逻辑。
///
/// 注意：`@FocusState` 必须由父视图持有并传入（焦点属于页面，不属于输入栏），
/// 所以这里用 `FocusState<Bool>.Binding`，而不是自己声明。
struct ComposerBar: View {
    @Bindable var model: ConnectionModel
    let session: PocketSession
    /// 选择器展开状态由父视图管理（菜单里只切换状态，真正的 picker 挂在页面上）。
    @Binding var showingPhotoPicker: Bool
    @Binding var showingCamera: Bool
    var focused: FocusState<Bool>.Binding
    @State private var previewingDraftIndex: Int? = nil

    /// 加号、输入框、发送三者统一高度。
    static let controlHeight: CGFloat = 36

    private var canSend: Bool {
        !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.draftImages.isEmpty
    }

    private var queuedMessages: [PocketQueuedMessage] {
        model.activeConversation?.queuedMessages ?? []
    }

    var body: some View {
        VStack(spacing: 8) {
            if !queuedMessages.isEmpty {
                QueuedMessagesTrayView(
                    items: queuedMessages,
                    onSendNow: { model.sendQueuedMessageImmediately($0) },
                    onEdit: {
                        model.editQueuedMessage($0)
                        focused.wrappedValue = true
                    },
                    onDelete: { model.removeQueuedMessage($0) }
                )
            }
            if let quote = model.outbox.pendingQuote {
                quoteBar(quote)
            }
            if !model.draftImages.isEmpty {
                draftImagesRow
            }
            inputRow
        }
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .top) { Rectangle().fill(PocketTheme.hairline).frame(height: 0.5) }
    }

    private func quoteBar(_ quote: PendingQuote) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(L10n.t("引用")) \(quote.sender) · #\(quote.sequence)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PocketChrome.brandText)
                Text(quote.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
                Capsule().fill(PocketTheme.brand).frame(width: 3)
            }
            Spacer(minLength: 0)
            Button { model.cancelQuote() } label: {
                Image(systemName: "xmark.circle.fill").font(.callout)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.t("取消引用"))
            .accessibilityIdentifier("composer-quote-cancel")
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: PocketTheme.Radius.control, style: .continuous))
        .padding(.horizontal)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer-quote-bar")
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var draftImagesRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(model.draftImages.enumerated()), id: \.element.id) { index, image in
                    ZStack(alignment: .topTrailing) {
                        Button {
                            focused.wrappedValue = false
                            previewingDraftIndex = index
                        } label: {
                            Image(uiImage: image.uiImage).resizable().scaledToFill()
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: PocketTheme.Radius.chip, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.t("预览图片"))
                        Button {
                            model.removeDraftImage(id: image.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill").font(.callout)
                                .foregroundStyle(.white, .black.opacity(0.55))
                        }
                        .offset(x: 5, y: -5)
                    }
                }
            }.padding(.horizontal).padding(.top, 6)
        }
        .fullScreenCover(isPresented: Binding(
            get: { previewingDraftIndex != nil && !model.draftImages.isEmpty },
            set: { if !$0 { previewingDraftIndex = nil } }
        )) {
            let entries = model.draftImages.map {
                FullscreenEntry(id: "draft-\($0.id.uuidString)", source: nil, preview: $0.uiImage)
            }
            FullscreenImageViewer(entries: entries, startIndex: previewingDraftIndex ?? 0)
        }
    }

    private var inputRow: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Menu {
                Button { showingPhotoPicker = true } label: {
                    Label(L10n.t("相册"), systemImage: "photo")
                }
                Button { showingCamera = true } label: {
                    Label(L10n.t("拍照"), systemImage: "camera")
                }
            } label: {
                Image(systemName: "plus")
                    .font(.body.weight(.semibold))
                    .pocketSystemGlassCircle(size: Self.controlHeight)
            }
            .accessibilityLabel(L10n.t("添加图片或拍照"))
            let placeholderText: String = {
                if model.isTurnRunning {
                    return model.busyEnterPreference == .steer
                        ? L10n.t("插话发送，立即引导当前回复")
                        : L10n.t("排队发送，完成后自动发出")
                }
                return L10n.t("发送消息")
            }()
            TextField(placeholderText, text: $model.draft, axis: .vertical).lineLimit(1...5)
                .focused(focused)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minHeight: Self.controlHeight)
                .pocketSystemGlassField(cornerRadius: Self.controlHeight / 2)
                  // 外接键盘回车 = 发送；但**中文输入法组字时要把回车让给输入法**，
                  // 否则回车会吞掉英文候选（2026-11-26 iPad 实测）。Shift+回车仍换行。
                  .onKeyPress(phases: .down) { press in
                      guard press.key == .return else { return .ignored }
                      // 只写日志、不改行为：确认「回车被谁吃掉」的真实事件顺序
                      DiagFileLog.log("composer return: marked=\(TextCompositionState.hasMarkedText) shift=\(press.modifiers.contains(.shift)) draftLen=\(model.draft.count)")
                      if TextCompositionState.hasMarkedText { return .ignored }
                      if press.modifiers.contains(.shift) { return .ignored }
                      guard canSend else { return .ignored }
                      focused.wrappedValue = false
                      model.sendMessage(in: session)
                      return .handled
                  }
                .accessibilityIdentifier("composer-field")
            let sendIcon = (model.isTurnRunning && model.busyEnterPreference == .steer) ? "arrow.right" : "arrow.up"
            Button {
                focused.wrappedValue = false
                model.sendMessage(in: session)
            } label: {
                if canSend {
                    Image(systemName: sendIcon)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: Self.controlHeight, height: Self.controlHeight)
                        .background(PocketTheme.brand, in: Circle())
                } else {
                    Image(systemName: sendIcon)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .pocketSystemGlassCircle(size: Self.controlHeight)
                }
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .animation(PocketMotion.animation(.easeOut(duration: 0.16)), value: canSend)
            .accessibilityLabel(L10n.t("发送消息"))
            .accessibilityIdentifier("send-button")
        }
        .padding(.horizontal)
        .padding(.top, 10)
        // iPad 候选栏仍需留足 24pt；iPhone 竖屏安全区上方收紧到 10pt，视觉更紧凑。
        .padding(.bottom, UIDevice.current.userInterfaceIdiom == .pad ? 24 : 10)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
    }
}

/// 输入栏正上方的「待发送消息」托盘卡片（对标 Antigravity / Notta macOS 排队样式）。
private struct QueuedMessagesTrayView: View {
    let items: [PocketQueuedMessage]
    let onSendNow: (PocketQueuedMessage) -> Void
    let onEdit: (PocketQueuedMessage) -> Void
    let onDelete: (PocketQueuedMessage) -> Void
    @State private var isExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(PocketMotion.animation(.easeInOut(duration: 0.16))) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(L10n.t("待发送消息"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(items.count)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
                    Text(L10n.t("当前回复完成后自动发送"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.up")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(spacing: 6) {
                    ForEach(items) { item in
                        HStack(alignment: .center, spacing: 8) {
                            if let thumb = item.attachments.first?.uiImage {
                                Image(uiImage: thumb)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 28, height: 28)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            Text(item.previewText)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            HStack(spacing: 2) {
                                trayIconButton("arrow.right", label: L10n.t("立即插话发送")) { onSendNow(item) }
                                trayIconButton("pencil", label: L10n.t("放回输入框编辑")) { onEdit(item) }
                                trayIconButton("trash", label: L10n.t("移出队列")) { onDelete(item) }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            Color(uiColor: .systemBackground),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(PocketTheme.hairline, lineWidth: 0.5)
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            Color(uiColor: .secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: PocketTheme.Radius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PocketTheme.Radius.control, style: .continuous)
                .stroke(PocketTheme.hairline, lineWidth: 0.5)
        )
        .padding(.horizontal)
        .padding(.top, 8)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .accessibilityIdentifier("queued-messages-tray")
    }

    private func trayIconButton(_ systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
