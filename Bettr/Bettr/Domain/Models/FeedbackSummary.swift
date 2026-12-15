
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

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
