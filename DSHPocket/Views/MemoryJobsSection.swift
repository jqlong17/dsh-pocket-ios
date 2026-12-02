import SwiftUI

/// 记忆页里的「生成任务」列表：进行中可停止，完成可查看候选，失败可移除。
struct MemoryJobsSection: View {
    let onReview: (MemoryGenerationCenter.Job) -> Void
    private let center = MemoryGenerationCenter.shared

    var body: some View {
        Section {
            ForEach(center.jobs) { job in
                row(job)
            }
        } header: {
            Label(L10n.t("生成任务"), systemImage: "sparkles")
        }
    }

    @ViewBuilder
    private func row(_ job: MemoryGenerationCenter.Job) -> some View {
        switch job.status {
        case .running:
            HStack(spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.title).font(.subheadline).lineLimit(1)
                    Text(L10n.t("正在生成…")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button(L10n.t("停止")) { center.cancel(job.id) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
            }
        case .done:
            Button {
                onReview(job)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.title).font(.subheadline).lineLimit(1).foregroundStyle(.primary)
                        Text(L10n.tf("%d 条候选", job.candidates.count))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .buttonStyle(.plain)
        case .failed:
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.title).font(.subheadline).lineLimit(1)
                    Text(job.error ?? L10n.t("生成失败"))
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Button(L10n.t("移除")) { center.dismiss(job.id) }
                    .buttonStyle(.borderless)
            }
        }
    }
}
