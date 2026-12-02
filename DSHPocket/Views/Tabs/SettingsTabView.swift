// SettingsTabView
//
// 设置从「右上角弹出」改成「底部第二个 tab」。
// 内容复用 AppSettingsSheet（它本来就是 Form + 分区），这里只去掉 sheet 的关闭按钮语义。

import SwiftUI

struct SettingsTabView: View {
    @Bindable var model: ConnectionModel

    var body: some View {
        NavigationStack {
            AppSettingsSheet(model: model, showsDoneButton: false)
                .navigationTitle(AppTab.settings.title)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}
