import Foundation

/// A user-created board that groups pinned clipboard items.
struct Pinboard: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var colorHex: String
    var createdAt: Date

    init(id: UUID = UUID(), name: String, colorHex: String = "#6C7BFF", createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.createdAt = createdAt
    }
}
