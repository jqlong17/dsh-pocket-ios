// SettingsTabView
//
// 1.2.0 的「设置」tab：只放偏好（外观/通知/隐私/关于）。
// 连接管理已迁到「机器」tab，这里不再出现主机与地址。
// 目前直接复用 AppSettingsSheet 的内容容器；后续把连接分区从它里面摘掉。

import SwiftUI

struct SettingsTabView: View {
    @Bindable var model: ConnectionModel

    var body: some View {
        NavigationStack {
            AppSettingsSheet(model: model)
        }
    }
}
