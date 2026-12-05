import Foundation

extension L10n {
    /// 跨端审批弹窗与横幅的英文文案。并入 `en`；拆分避免主字典超过 app 层 600 行。
    static let enApproval: [String: String] = [
        "需要授权": "Approval required",
        "工具 %@ 请求越权执行": "Tool %@ requests privileged execution",
        "拒绝": "Reject",
        "允许一次": "Allow once",
        "提交中…": "Submitting…",
        "留给电脑端处理": "Leave for computer",
        "等待授权": "Waiting for approval",
        "去处理": "Review",
        "审批提交失败，请重试": "Couldn't submit approval. Try again.",
        "待授权：工具 %@": "Approval needed: tool %@",
        "权限审批": "Permission approval",
        "浅色": "Light",
        "深色": "Dark",
        "复制代码": "Copy code",
    ]
}
