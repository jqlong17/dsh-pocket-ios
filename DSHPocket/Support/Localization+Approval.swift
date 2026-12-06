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
        "代码": "Code",
        "电脑与连接": "Computers & Connection",
        "点一行即切换；点右侧箭头展开多条地址，左滑可重命名或删除整台。": "Tap a row to switch. Tap the arrow to view addresses, or swipe left to rename or delete.",
        "复制地址": "Copy address",
        "智能选路": "Smart Routing",
        "会话与工具": "Sessions & Tools",
        "已同意": "Accepted",
        "未同意": "Not accepted",
        "开发者与诊断": "Developer & Diagnostics",
        "已复制诊断信息": "Diagnostics copied",
        "诊断": "Diagnostics",
        "连接详情": "Connection details",
        "已保存地址": "Saved addresses",
        "切换到这台电脑": "Switch to this computer",
        "管理": "Manage",
    ]
}
