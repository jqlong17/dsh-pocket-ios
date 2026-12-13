// InvertedTimelineView
//
// 工业级倒置虚拟化聊天时间线（参考 element-x-ios TimelineTableViewController）：
// - UITableView 仅做垂直翻转（scaleX: 1, y: -1），滚动条保留右侧、横向布局零影响；
// - 行 0 即视觉最底部，进页 0ms 天生贴底，彻底消除默认锚点与多轮补滚竞态；
// - DiffableDataSource + UIHostingConfiguration 真虚拟化复用 Cell，消灭长会话内存尖峰；
// - renderDigest 差异比对，流式输出仅 reconfigure 当前 1 行，历史行零重绘；
// - 拖动期间暂停结构变更（canApplySnapshot），上滑读历史零跳动。

import SwiftUI
import UIKit
import DSHKit

struct TimelineRowItem: Identifiable {
    enum Kind {
        case message(PocketMessage, isCompact: Bool)
        case group(PocketStepGroup, expanded: Bool, loading: Bool)
        case failure(TurnFailureNotice)
        case headerStatus(isLoadingOlder: Bool, historyLoadFailed: Bool)
    }

    let id: String
    let kind: Kind
    let topGap: CGFloat
    let renderDigest: Int
}

struct InvertedTimelineCallbacks {
    var onToggleProcess: (PocketStepGroup) -> Void
    var onRetryHistory: () -> Void
    var onLongPress: (CGPoint) -> Void
    var onTapBackground: () -> Void
    var onScrollState: (_ isAtBottom: Bool, _ isUserInteracting: Bool) -> Void
    var onReachOldestEdge: () -> Void
    var onFirstAppear: () -> Void
    var onSnapshotApplied: (_ reconfigured: Int, _ hasContent: Bool) -> Void
    var onProgrammaticScrollToBottom: () -> Void
}

struct InvertedTimelineView: UIViewControllerRepresentable {
    let sessionId: String
    let rows: [TimelineRowItem]
    let model: ConnectionModel
    let scrollToBottomTick: Int
    let scrollToTopTick: Int
    let scrollTargetRowID: String?
    let scrollTargetTick: Int
    let callbacks: InvertedTimelineCallbacks

    func makeUIViewController(context: Context) -> InvertedTimelineViewController {
        InvertedTimelineViewController(model: model, callbacks: callbacks)
    }

    func updateUIViewController(_ controller: InvertedTimelineViewController, context: Context) {
        controller.callbacks = callbacks
        controller.apply(
            sessionId: sessionId,
            rows: rows,
            scrollToBottomTick: scrollToBottomTick,
            scrollToTopTick: scrollToTopTick,
            scrollTargetRowID: scrollTargetRowID,
            scrollTargetTick: scrollTargetTick
        )
    }
}

final class InvertedTimelineCell: UITableViewCell {
    static let reuseIdentifier = "InvertedTimelineCell"

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }
}

final class InvertedTimelineViewController: UIViewController, UITableViewDelegate, UIGestureRecognizerDelegate {
    private enum Section: Hashable { case main }

    private let model: ConnectionModel
    var callbacks: InvertedTimelineCallbacks

    private let tableView = UITableView(frame: .zero, style: .plain)
    private var dataSource: UITableViewDiffableDataSource<Section, String>?

    private var currentSessionId: String = ""
    private var orderedIDs: [String] = []
    private var rowsByID: [String: TimelineRowItem] = [:]

    private var isDraggingScrollView = false
    private var pendingRows: [TimelineRowItem]?
    private var pendingSessionId: String?

    private var lastScrollToBottomTick: Int = -1
    private var lastScrollToTopTick: Int = -1
    private var lastScrollTargetTick: Int = -1
    private var hasNotifiedAppear = false
    private var lastReportedAtBottom: Bool?
    private var lastLayoutWidth: CGFloat = 0

    init(model: ConnectionModel, callbacks: InvertedTimelineCallbacks) {
        self.model = model
        self.callbacks = callbacks
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.register(InvertedTimelineCell.self, forCellReuseIdentifier: InvertedTimelineCell.reuseIdentifier)
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.backgroundColor = .clear
        tableView.keyboardDismissMode = .interactive
        tableView.showsVerticalScrollIndicator = true
        tableView.estimatedRowHeight = 88
        tableView.rowHeight = UITableView.automaticDimension
        tableView.selfSizingInvalidation = .enabledIncludingConstraints
        tableView.sectionHeaderTopPadding = 0
        // 仅垂直翻转：row 0 在视觉底部，右侧滚动条与水平交互保持原生方向。
        tableView.transform = CGAffineTransform(scaleX: 1, y: -1)
        tableView.contentInset = UIEdgeInsets(top: 16, left: 0, bottom: 12, right: 0)
        tableView.verticalScrollIndicatorInsets = tableView.contentInset
        tableView.delegate = self

        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleBackgroundTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        tableView.addGestureRecognizer(tap)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        tableView.addGestureRecognizer(longPress)

        configureDataSource()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !hasNotifiedAppear {
            hasNotifiedAppear = true
            callbacks.onFirstAppear()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = effectiveContainerWidth
        if lastLayoutWidth > 0, abs(width - lastLayoutWidth) > 1, !orderedIDs.isEmpty {
            lastLayoutWidth = width
            // 屏幕旋转或分屏变宽时重排可见气泡最大宽度。
            if let dataSource {
                var snap = dataSource.snapshot()
                snap.reconfigureItems(snap.itemIdentifiers)
                dataSource.apply(snap, animatingDifferences: false)
            }
        } else if lastLayoutWidth == 0, width > 0 {
            lastLayoutWidth = width
        }
    }

    private var effectiveContainerWidth: CGFloat {
        let raw = tableView.bounds.width > 0
            ? tableView.bounds.width
            : (view.window?.windowScene?.screen.bounds.width ?? 393)
        return min(720, max(280, raw))
    }

    private func configureDataSource() {
        dataSource = UITableViewDiffableDataSource<Section, String>(tableView: tableView) { [weak self] tableView, indexPath, id in
            let cell = tableView.dequeueReusableCell(withIdentifier: InvertedTimelineCell.reuseIdentifier, for: indexPath)
            guard let self, let item = self.rowsByID[id] else { return cell }

            let width = self.effectiveContainerWidth
            let model = self.model
            let callbacks = self.callbacks

            cell.contentConfiguration = UIHostingConfiguration {
                Self.makeRowView(item: item, model: model, containerWidth: width, callbacks: callbacks)
                    .padding(.top, item.topGap)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
            }
            .margins(.all, 0)
            .minSize(height: 1)
            .background(Color.clear)

            // 翻转 contentView 回正，避免翻转 cell 导致自算高异常（同 element-x-ios）。
            cell.contentView.transform = CGAffineTransform(scaleX: 1, y: -1)
            return cell
        }
        dataSource?.defaultRowAnimation = .none
    }

    @ViewBuilder
    private static func makeRowView(
        item: TimelineRowItem,
        model: ConnectionModel,
        containerWidth: CGFloat,
        callbacks: InvertedTimelineCallbacks
    ) -> some View {
        switch item.kind {
        case .message(let message, let isCompact):
            MessageRow(message: message, model: model, isCompact: isCompact, containerWidth: containerWidth)
        case .group(let group, let expanded, let loading):
            ProcessRow(group: group, expanded: expanded, loading: loading, model: model) {
                callbacks.onToggleProcess(group)
            }
        case .failure(let failure):
            TurnFailureRow(failure: failure)
        case .headerStatus(let isLoadingOlder, let historyLoadFailed):
            TimelineTopStatusRow(
                isLoadingOlder: isLoadingOlder,
                historyLoadFailed: historyLoadFailed,
                onRetry: callbacks.onRetryHistory
            )
        }
    }

    func apply(
        sessionId: String,
        rows: [TimelineRowItem],
        scrollToBottomTick: Int,
        scrollToTopTick: Int,
        scrollTargetRowID: String?,
        scrollTargetTick: Int
    ) {
        let sessionChanged = sessionId != currentSessionId
        if sessionChanged {
            currentSessionId = sessionId
            pendingRows = nil
            pendingSessionId = nil
            lastReportedAtBottom = nil
            lastScrollToBottomTick = scrollToBottomTick
            lastScrollToTopTick = scrollToTopTick
            lastScrollTargetTick = scrollTargetTick
            commitRows(rows, reload: true, pinToBottom: true)
            return
        }

        if isDraggingScrollView {
            let nextIDs = rows.reversed().map(\.id)
            if nextIDs != orderedIDs {
                pendingRows = rows
                pendingSessionId = sessionId
            } else {
                // 拖动中只允许对已有行做原地内容更新（如流式文字），绝不插删行造成跳动。
                commitRows(rows, reload: false, pinToBottom: false)
            }
        } else {
            let wasEmpty = orderedIDs.isEmpty
            commitRows(rows, reload: wasEmpty && !rows.isEmpty, pinToBottom: wasEmpty && !rows.isEmpty)
        }

        if scrollToBottomTick != lastScrollToBottomTick {
            lastScrollToBottomTick = scrollToBottomTick
            if !isDraggingScrollView {
                scrollToBottom(animated: false)
            }
        }
        if scrollToTopTick != lastScrollToTopTick {
            lastScrollToTopTick = scrollToTopTick
            scrollToOldest(animated: false)
        }
        if scrollTargetTick != lastScrollTargetTick, let targetID = scrollTargetRowID {
            lastScrollTargetTick = scrollTargetTick
            scrollToRowTop(id: targetID, animated: false)
        }
    }

    private func commitRows(_ rows: [TimelineRowItem], reload: Bool, pinToBottom: Bool) {
        guard let dataSource else { return }

        // 倒置表：最新消息放索引 0（视觉底部）。
        let reversedRows = Array(rows.reversed())
        let nextIDs = reversedRows.map(\.id)

        var nextMap: [String: TimelineRowItem] = Dictionary(minimumCapacity: reversedRows.count)
        var reconfiguredIDs: [String] = []
        for row in reversedRows {
            nextMap[row.id] = row
            if let old = rowsByID[row.id], old.renderDigest != row.renderDigest {
                reconfiguredIDs.append(row.id)
            }
        }

        let structureChanged = nextIDs != orderedIDs
        guard reload || structureChanged || !reconfiguredIDs.isEmpty else { return }

        orderedIDs = nextIDs
        rowsByID = nextMap

        var snapshot = NSDiffableDataSourceSnapshot<Section, String>()
        snapshot.appendSections([.main])
        snapshot.appendItems(nextIDs, toSection: .main)

        if reload {
            dataSource.applySnapshotUsingReloadData(snapshot)
            if pinToBottom {
                let bottomY = -tableView.adjustedContentInset.top
                if abs(tableView.contentOffset.y - bottomY) > 1 {
                    tableView.contentOffset = CGPoint(x: 0, y: bottomY)
                }
            }
            callbacks.onSnapshotApplied(0, !nextIDs.isEmpty)
        } else {
            if !reconfiguredIDs.isEmpty {
                let existing = Set(nextIDs)
                let valid = reconfiguredIDs.filter { existing.contains($0) }
                if !valid.isEmpty {
                    snapshot.reconfigureItems(valid)
                }
            }
            dataSource.apply(snapshot, animatingDifferences: false)
            callbacks.onSnapshotApplied(reconfiguredIDs.count, !nextIDs.isEmpty)
        }
    }

    private func scrollToBottom(animated: Bool) {
        let bottomOffset = CGPoint(x: 0, y: -tableView.adjustedContentInset.top)
        tableView.setContentOffset(bottomOffset, animated: animated)
        callbacks.onProgrammaticScrollToBottom()
    }

    private func scrollToOldest(animated: Bool) {
        guard !orderedIDs.isEmpty else { return }
        let lastIndex = IndexPath(row: orderedIDs.count - 1, section: 0)
        tableView.scrollToRow(at: lastIndex, at: .bottom, animated: animated)
    }

    private func scrollToRowTop(id: String, animated: Bool) {
        guard let indexPath = dataSource?.indexPath(for: id) else { return }
        // 翻转表里的 .bottom 对应视觉视口顶部。
        tableView.scrollToRow(at: indexPath, at: .bottom, animated: animated)
    }

    // MARK: - UIScrollViewDelegate

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isDraggingScrollView = true
        notifyScrollState(isUserInteracting: true)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        isDraggingScrollView = false
        flushPendingIfNeeded()
        if !decelerate {
            notifyScrollState(isUserInteracting: false)
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        isDraggingScrollView = false
        flushPendingIfNeeded()
        notifyScrollState(isUserInteracting: false)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        notifyScrollState(isUserInteracting: isDraggingScrollView)
        checkOldestEdge(scrollView)
    }

    private func flushPendingIfNeeded() {
        guard !isDraggingScrollView,
              let rows = pendingRows,
              pendingSessionId == currentSessionId else { return }
        pendingRows = nil
        pendingSessionId = nil
        commitRows(rows, reload: false, pinToBottom: false)
    }

    private func notifyScrollState(isUserInteracting: Bool) {
        let distanceFromBottom = max(0, tableView.contentOffset.y + tableView.adjustedContentInset.top)
        let atBottom = ScrollFollowPolicy.isAtBottom(distanceFromBottom: distanceFromBottom)
        if isUserInteracting || lastReportedAtBottom != atBottom {
            lastReportedAtBottom = atBottom
            callbacks.onScrollState(atBottom, isUserInteracting)
        }
    }

    private func checkOldestEdge(_ scrollView: UIScrollView) {
        let contentH = scrollView.contentSize.height
        let visibleH = scrollView.bounds.height
        guard contentH > visibleH + 40 else { return }
        let maxOffsetY = contentH - visibleH + scrollView.adjustedContentInset.bottom
        let distanceToOldest = maxOffsetY - scrollView.contentOffset.y
        let distanceFromBottom = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        if distanceFromBottom > 60 && distanceToOldest < 120 {
            callbacks.onReachOldestEdge()
        }
    }

    // MARK: - Gestures

    @objc private func handleBackgroundTap() {
        callbacks.onTapBackground()
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        let windowPoint = recognizer.location(in: nil)
        callbacks.onLongPress(windowPoint)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

private struct TimelineTopStatusRow: View {
    let isLoadingOlder: Bool
    let historyLoadFailed: Bool
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            if isLoadingOlder {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.7)
                    Text(L10n.t("加载更早消息…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            if historyLoadFailed {
                HStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.secondary)
                    Text(L10n.t("更早的历史没加载出来"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L10n.t("重试"), action: onRetry)
                        .font(.caption.weight(.semibold))
                        .accessibilityIdentifier("retry-history")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(.bottom, 8)
    }
}
