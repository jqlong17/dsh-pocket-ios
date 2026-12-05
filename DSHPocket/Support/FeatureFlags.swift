import Foundation

/// 应用级功能总开关：用于提审前收口尚未定型的实验能力，同时保留底层代码与单元测试可编译。
enum FeatureFlags {
    /// 记忆功能（底部 Tab / 设置区块 / 会话与消息长按「生成记忆」）暂缓随当前 App Store 版本开放。
    static let memory = false
}
