// InvertedTimelineView
//
// 零业务依赖的纯 UI 倒置虚拟化聊天时间线组件（仅依赖 SwiftUI + UIKit，可直接抽为独立 Package 供多产品复用）：
// - UITableView 仅做垂直翻转（scaleX: 1, y: -1），滚动条保留右侧、横向布局零影响；
// - 行 0 即视觉最底部，进页 0ms 天生贴底，彻底消除默认锚点与多轮补滚竞态；
// - DiffableDataSource + UIHostingConfiguration 真虚拟化复用 Cell，消灭长会话内存尖峰；
// - renderDigest 差异比对，流式输出仅 reconfigure 当前 1 行，历史行零重绘；
// - 拖动期间暂停结构变更，上滑读历史零跳动。

import SwiftUI
import UIKit

/// 任意业务消息行只需满足此协议即可接入 `InvertedTimelineView`。
public protocol TimelineRow: Identifiable where ID == String {
    var topGap: CGFloat { get }
    var renderDigest: Int { get }
}

/// 纯 UI 交互与生命周期回调（不携带任何业务类型）。
public struct InvertedTimelineCallbacks {
    public var onLongPress: (_ windowPoint: CGPoint, _ rowID: String?, _ rowWindowFrame: CGRect?) -> Void
    public var onTapBackground: () -> Void
    public var onScrollState: (_ isAtBottom: Bool, _ isUserInteracting: Bool) -> Void
    public var onReachOldestEdge: () -> Void
    public var onFirstAppear: () -> Void
    public var onSnapshotApplied: (_ reconfigured: Int, _ hasContent: Bool) -> Void
    public var onProgrammaticScrollToBottom: () -> Void

    public init(
        onLongPress: @escaping (_ windowPoint: CGPoint, _ rowID: String?, _ rowWindowFrame: CGRect?) -> Void = { _, _, _ in },
        onTapBackground: @escaping () -> Void = {},
        onScrollState: @escaping (_ isAtBottom: Bool, _ isUserInteracting: Bool) -> Void = { _, _ in },
        onReachOldestEdge: @escaping () -> Void = {},
        onFirstAppear: @escaping () -> Void = {},
        onSnapshotApplied: @escaping (_ reconfigured: Int, _ hasContent: Bool) -> Void = { _, _ in },
        onProgrammaticScrollToBottom: @escaping () -> Void = {}
    ) {
        self.onLongPress = onLongPress
        self.onTapBackground = onTapBackground
        self.onScrollState = onScrollState
        self.onReachOldestEdge = onReachOldestEdge
        self.onFirstAppear = onFirstAppear
        self.onSnapshotApplied = onSnapshotApplied
        self.onProgrammaticScrollToBottom = onProgrammaticScrollToBottom
    }
}

/// 通用泛型倒置虚拟化列表（DSH Pocket 电脑 Tab / 1.3.0 手机 Tab / PobBot iOS 可 100% 共用）。
public struct InvertedTimelineView<Row: TimelineRow, RowContent: View>: UIViewControllerRepresentable {
    public let contextId: String
    public let rows: [Row]
    public let scrollToBottomTick: Int
    public let scrollToTopTick: Int
    public let scrollTargetRowID: String?
    public let scrollTargetTick: Int
    public let bottomThreshold: CGFloat
    public let maxContentWidth: CGFloat
    public let callbacks: InvertedTimelineCallbacks
    public let rowContent: (_ row: Row, _ containerWidth: CGFloat) -> RowContent

    public init(
        contextId: String,
        rows: [Row],
        scrollToBottomTick: Int,
        scrollToTopTick: Int,
        scrollTargetRowID: String?,
        scrollTargetTick: Int,
        bottomThreshold: CGFloat = 48,
        maxContentWidth: CGFloat = 720,
        callbacks: InvertedTimelineCallbacks,
        @ViewBuilder rowContent: @escaping (_ row: Row, _ containerWidth: CGFloat) -> RowContent
    ) {
        self.contextId = contextId
        self.rows = rows
        self.scrollToBottomTick = scrollToBottomTick
        self.scrollToTopTick = scrollToTopTick
        self.scrollTargetRowID = scrollTargetRowID
        self.scrollTargetTick = scrollTargetTick
        self.bottomThreshold = bottomThreshold
        self.maxContentWidth = maxContentWidth
        self.callbacks = callbacks
        self.rowContent = rowContent
    }

    public func makeUIViewController(context: Context) -> InvertedTimelineViewController<Row, RowContent> {
        InvertedTimelineViewController(
            bottomThreshold: bottomThreshold,
            maxContentWidth: maxContentWidth,
            callbacks: callbacks,
            rowContent: rowContent
        )
    }

    public func updateUIViewController(_ controller: InvertedTimelineViewController<Row, RowContent>, context: Context) {
        controller.callbacks = callbacks
        controller.rowContent = rowContent
        controller.apply(
            contextId: contextId,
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

public final class InvertedTimelineViewController<Row: TimelineRow, RowContent: View>: UIViewController, UITableViewDelegate, UIGestureRecognizerDelegate {
    private enum Section: Hashable { case main }

    private let bottomThreshold: CGFloat
    private let maxContentWidth: CGFloat
    var callbacks: InvertedTimelineCallbacks
    var rowContent: (_ row: Row, _ containerWidth: CGFloat) -> RowContent

    private let tableView = UITableView(frame: .zero, style: .plain)
    private var dataSource: UITableViewDiffableDataSource<Section, String>?

    private var currentContextId: String = ""
    private var orderedIDs: [String] = []
    private var rowsByID: [String: Row] = [:]

    private var isDraggingScrollView = false
    private var pendingRows: [Row]?
    private var pendingContextId: String?

    private var lastScrollToBottomTick: Int = -1
    private var lastScrollToTopTick: Int = -1
    private var lastScrollTargetTick: Int = -1
    private var hasNotifiedAppear = false
    private var lastReportedAtBottom: Bool?
    private var lastLayoutWidth: CGFloat = 0

    init(
        bottomThreshold: CGFloat,
        maxContentWidth: CGFloat,
        callbacks: InvertedTimelineCallbacks,
        rowContent: @escaping (_ row: Row, _ containerWidth: CGFloat) -> RowContent
    ) {
        self.bottomThreshold = bottomThreshold
        self.maxContentWidth = maxContentWidth
        self.callbacks = callbacks
        self.rowContent = rowContent
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    public override func viewDidLoad() {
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

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !hasNotifiedAppear {
            hasNotifiedAppear = true
            callbacks.onFirstAppear()
        }
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = effectiveContainerWidth
        if lastLayoutWidth > 0, abs(width - lastLayoutWidth) > 1, !orderedIDs.isEmpty {
            lastLayoutWidth = width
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
        return min(maxContentWidth, max(280, raw))
    }

    private func configureDataSource() {
        dataSource = UITableViewDiffableDataSource<Section, String>(tableView: tableView) { [weak self] tableView, indexPath, id in
            let cell = tableView.dequeueReusableCell(withIdentifier: InvertedTimelineCell.reuseIdentifier, for: indexPath)
            guard let self, let item = self.rowsByID[id] else { return cell }

            let width = self.effectiveContainerWidth
            let maxWidth = self.maxContentWidth
            let builder = self.rowContent

            cell.contentConfiguration = UIHostingConfiguration {
                builder(item, width)
                    .padding(.top, item.topGap)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: maxWidth)
                    .frame(maxWidth: .infinity)
            }
            .margins(.all, 0)
            .minSize(height: 1)
            .background(Color.clear)

            // 翻转 contentView 回正，避免翻转 cell 导致自算高异常。
            cell.contentView.transform = CGAffineTransform(scaleX: 1, y: -1)
            return cell
        }
        dataSource?.defaultRowAnimation = .none
    }

    func apply(
        contextId: String,
        rows: [Row],
        scrollToBottomTick: Int,
        scrollToTopTick: Int,
        scrollTargetRowID: String?,
        scrollTargetTick: Int
    ) {
        let contextChanged = contextId != currentContextId
        if contextChanged {
            currentContextId = contextId
            pendingRows = nil
            pendingContextId = nil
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
                pendingContextId = contextId
            } else {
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

    private func commitRows(_ rows: [Row], reload: Bool, pinToBottom: Bool) {
        guard let dataSource else { return }

        let reversedRows = Array(rows.reversed())
        let nextIDs = reversedRows.map(\.id)

        var nextMap: [String: Row] = Dictionary(minimumCapacity: reversedRows.count)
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
        tableView.scrollToRow(at: indexPath, at: .bottom, animated: animated)
    }

    // MARK: - UIScrollViewDelegate

    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isDraggingScrollView = true
        notifyScrollState(isUserInteracting: true)
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        isDraggingScrollView = false
        flushPendingIfNeeded()
        if !decelerate {
            notifyScrollState(isUserInteracting: false)
        }
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        isDraggingScrollView = false
        flushPendingIfNeeded()
        notifyScrollState(isUserInteracting: false)
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        notifyScrollState(isUserInteracting: isDraggingScrollView)
        checkOldestEdge(scrollView)
    }

    private func flushPendingIfNeeded() {
        guard !isDraggingScrollView,
              let rows = pendingRows,
              pendingContextId == currentContextId else { return }
        pendingRows = nil
        pendingContextId = nil
        commitRows(rows, reload: false, pinToBottom: false)
    }

    private func notifyScrollState(isUserInteracting: Bool) {
        let distanceFromBottom = max(0, tableView.contentOffset.y + tableView.adjustedContentInset.top)
        let atBottom = distanceFromBottom <= bottomThreshold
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
        let tablePoint = recognizer.location(in: tableView)
        let indexPath = tableView.indexPathForRow(at: tablePoint)
        let rowID = indexPath.flatMap { dataSource?.itemIdentifier(for: $0) }
        let rowFrame: CGRect? = indexPath.flatMap { ip in
            guard let cell = tableView.cellForRow(at: ip) else { return nil }
            return cell.convert(cell.bounds, to: nil)
        }
        callbacks.onLongPress(windowPoint, rowID, rowFrame)
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
