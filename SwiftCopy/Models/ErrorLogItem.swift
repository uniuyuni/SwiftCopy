import Foundation

nonisolated struct ErrorLogItem: Identifiable, Equatable, Sendable {
    let id = UUID()
    let date: Date
    let message: String
    let fileURL: URL?
}
