
import Foundation
import GRDB

struct FeedbackSummary: Identifiable, Codable, Equatable, Hashable, FetchableRecord, MutablePersistableRecord {
    var id: Int64?
    var scriptId: Int64
    var accuracy: Double
    var missingWordCount: Int
    var addedWordCount: Int
    var replacedWordCount: Int
    var practiceDuration: Double
    var createdAt: Date
    var sessionID: String = UUID().uuidString.lowercased()
    /// nil은 원래 본문을 복구할 수 없는 마이그레이션 전 기록을 뜻한다.
    var sentenceSnapshot: String? = nil

    static let script = belongsTo(Script.self)
    static let feedbackDetails = hasMany(FeedbackDetail.self)

    static var databaseTableName: String = "feedback_summary"

    /// 시각이 같을 때도 기기별 로컬 정수 ID가 아닌 고정 UUID로 순서를 결정한다.
    static func chronological(_ lhs: FeedbackSummary, _ rhs: FeedbackSummary) -> Bool {
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
        return lhs.sessionID < rhs.sessionID
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
