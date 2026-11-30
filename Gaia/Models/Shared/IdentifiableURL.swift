import Foundation

struct IdentifiableURL: Identifiable {
    let id = UUID() // Unique identifier for each URL
    let url: URL
}
