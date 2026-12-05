// JobsToolbarButton

import SwiftUI
import Security
import DSHKit
import VisionKit
import AVFoundation
import Observation
import PhotosUI
import UIKit
import Photos
import os
import AudioToolbox
import ImageIO
import UserNotifications


/// 右上角后台任务入口。
///
/// 刻意不持有 model：只要它读 model 上的任何状态，工具栏就会随任务名单刷新反复求值，
/// 图标看起来会跟着任务数变。这里只收一个动作，弹窗由页面自己管。
struct JobsToolbarButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "checklist")
        }
        .accessibilityLabel(L10n.t("后台任务"))
    }
}

/// 右上角插件入口，位置在「后台任务」左侧。
///
/// 和 `JobsToolbarButton` 一样刻意不持有 model——它只收一个动作，
/// 否则工具栏会随插件列表刷新反复求值。
struct PluginToolbarButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "puzzlepiece.extension")
        }
        .accessibilityLabel(L10n.t("插件"))
        .accessibilityIdentifier("plugin-button")
    }
}

enum PocketChrome {
    /// 品牌绿（动态明暗双态，透传至 `PocketTheme` 单真源）。
    static let brand = PocketTheme.brand
    /// 品牌文字/图标/链接色（浅色底深墨绿、深色底柔薄荷绿，双态 AAA 对比度）。
    static let brandText = PocketTheme.brandText

    /// 对话页画布背景（跟随系统明暗模式，不再写死浅灰）。
    static let chatBackground = PocketTheme.chatBackground
    static let listRowHeight: CGFloat = 68
    static let listIconSize: CGFloat = 40
    static let listIconRadius: CGFloat = PocketTheme.Radius.control
    static let separatorInset: CGFloat = 20
    static let bubbleRadius: CGFloat = PocketTheme.Radius.userBubble
    static let bubblePaddingH: CGFloat = 14
    static let bubblePaddingV: CGFloat = 10
    static let bubbleMaxWidthRatio: CGFloat = 0.75
    static let messageSpacing: CGFloat = 8
    static let avatarSize: CGFloat = 36
}

extension View {
    /// 系统玻璃按钮，和设置页右上角「完成」同一套。不自己描边。
    @ViewBuilder
    func pocketSystemGlassButton() -> some View {
        if #available(iOS 26, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.plain)
        }
    }

    @ViewBuilder
    func pocketSystemGlassField(cornerRadius: CGFloat = 18) -> some View {
        if #available(iOS 26, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self.background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    /// 圆形玻璃控件。高度由调用方给定，不额外外扩，便于和输入框对齐。
    @ViewBuilder
    func pocketSystemGlassCircle(size: CGFloat) -> some View {
        if #available(iOS 26, *) {
            self
                .frame(width: size, height: size)
                .glassEffect(.regular, in: Circle())
        } else {
            self
                .frame(width: size, height: size)
                .background(Color(uiColor: .secondarySystemBackground), in: Circle())
        }
    }
}
