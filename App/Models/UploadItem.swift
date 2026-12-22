import CoveKit
import Foundation

/// 一个要上传的文件和它传到哪一步了。整个存盘，App 被收回后接着来。
struct UploadItem: Codable, Identifiable, Equatable, Sendable {
    enum Stage: Codable, Equatable, Sendable {
        case waiting, uploading
        /// 内容传完了，等服务器合并、确认。进度到头不等于传完。
        case finishing
        /// 重名，等用户决定。
        case conflict
        case failed(String)
        case done
    }

    enum Resolution: String, Codable, Sendable { case keepBoth, overwrite, skip }

    let id: UUID
    /// 一次选的几个是一批，重名时可以一起决定。
    let batch: UUID
    let folder: CloudreveURI
    let originalName: String
    let size: Int64
    let lastModified: Date?

    var name: String
    var stage = Stage.waiting
    var resolution: Resolution?
    /// “保留两者”已经试到第几个。
    var copyNumber = 0
    var session: UploadSession?
    /// 作废了、服务器上的占位还没清掉的会话。重开之前要先清，不然会和自己重名。
    var stale: UploadSession?
    /// 覆盖前的版本编号，核对时用来认出新版本。
    var replacing: String?
    /// 传好的块：序号 → ETag（没有的存空串）。
    var finished: [Int: String] = [:]

    init(name: String, size: Int64, lastModified: Date?, folder: CloudreveURI, batch: UUID) {
        id = UUID()
        self.batch = batch
        self.folder = folder
        originalName = name
        self.name = name
        self.size = size
        self.lastModified = lastModified
    }

    var uri: CloudreveURI { folder.appending(name) }

    var isActive: Bool {
        switch stage {
        case .waiting, .uploading, .finishing: true
        case .conflict, .failed, .done: false
        }
    }

    /// 已经确认收到的字节数。
    var finishedBytes: Int64 {
        guard let session else { return stage == .done ? size : 0 }
        let chunks = session.chunks(of: size)
        return finished.keys.reduce(0) { $0 + (chunks.indices.contains($1) ? Int64(chunks[$1].count) : 0) }
    }

    /// 从头来过。
    mutating func reset() {
        stage = .waiting
        stale = session ?? stale
        session = nil
        replacing = nil
        finished = [:]
    }
}
