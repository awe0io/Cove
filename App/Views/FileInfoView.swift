import CoveKit
import SwiftUI

struct FileInfoView: View {
    let file: RemoteFile

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("位置", value: folder)
                if !file.isFolder { LabeledContent("大小", value: file.size.formatted(.byteCount(style: .file))) }
                LabeledContent("修改时间", value: file.updatedAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("创建时间", value: file.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }

    private var folder: String { (["文件"] + file.uri.path.dropLast()).joined(separator: " / ") }
}
