import SlateSyncDomain
import SwiftUI

/// Source rows and record indices are addresses within one merge only.
struct ConflictReview: Identifiable {
    let id = UUID()
    let status: ResolveRecordStatus
    let table: UUID
    let generation: Int
}

enum ConflictChoice {
    case source(ResolveSourceOption)
    case take(String)
}

struct ConflictReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let status: ResolveRecordStatus
    let records: [EditableRecognitionRecord]
    let document: PreparedDocument?
    let confirm: (ConflictChoice) -> Void
    @State private var pageIndex = 0

    // The original may be absent in a portable or locally entered task.
    private var sourcePages: [Int] {
        let indices = status.takeConflict?.records ?? [status.recordIndex]
        return Array(Set(indices.compactMap { records.indices.contains($0) ? records[$0].sourcePage : nil })).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr(status.sourceOptions == nil ? "核对 Take" : "选择素材来源")).font(.headline)
            Text(verbatim: [status.fileName, L10n.tr("第 {0} 条", [String(status.recordIndex + 1)])].compactMap { $0 }.joined(separator: " · "))
            if let document, !document.pages.isEmpty {
                if sourcePages.count > 1 {
                    Picker(L10n.tr("原页"), selection: $pageIndex) {
                        ForEach(sourcePages, id: \.self) { page in
                            if let index = document.pages.firstIndex(where: { $0.pageNumber == page }) {
                                Text(L10n.tr("第 {0} 页", [String(page)])).tag(index)
                            }
                        }
                    }
                }
                MediaPreviewView(document: document, pageIndex: $pageIndex).frame(minHeight: 180)
                    .onAppear {
                        if let first = sourcePages.first, let index = document.pages.firstIndex(where: { $0.pageNumber == first }) {
                            pageIndex = index
                        }
                    }
            }
            if let options = status.sourceOptions {
                if options.isEmpty { Text(L10n.tr("当前工作表找不到已确认的来源，请核对源表或匹配文件名。")) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(options, id: \.row) { option in
                            Button {
                                confirm(.source(option))
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(verbatim: [L10n.tr("CSV 第 {0} 行", [String(option.row + 2)]), option.identity.day,
                                                    option.identity.startTC].filter { !$0.isEmpty }.joined(separator: " · "))
                                    Text(verbatim: option.identity.path.isEmpty ? option.identity.file : option.identity.path)
                                        .font(.caption).textSelection(.disabled)
                                    if !option.selectable { Text(L10n.tr("来源信息重复，暂时无法区分")).font(.caption) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.disabled(!option.selectable)
                        }
                    }
                }.frame(maxHeight: 150)
            } else if let take = status.takeConflict {
                Text(L10n.tr("核对原页后，将所选 Take 用于这 {0} 条识别记录。", [String(take.records.count)]))
                ViewThatFits {
                    HStack { takeButtons(take) }
                    ScrollView(.horizontal) { HStack { takeButtons(take) } }
                }
            }
            HStack {
                Spacer()
                Button(L10n.tr("保留待核对")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(minWidth: 450, idealWidth: 640, maxWidth: 760)
    }

    @ViewBuilder private func takeButtons(_ conflict: ResolveTakeConflict) -> some View {
        ForEach(conflict.values, id: \.self) { value in
            Button(L10n.tr("采用 Take {0}", [value])) { confirm(.take(value)) }
        }
    }
}
