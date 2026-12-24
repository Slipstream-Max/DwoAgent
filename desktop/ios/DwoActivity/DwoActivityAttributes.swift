import ActivityKit
import Foundation

@available(iOS 16.2, *)
struct DwoActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    let running: Int
    let title: String
    let body: String
    let done: Int?
    let total: Int?
    let finished: Bool
    let english: Bool
    let token: String

    var link: URL? { URL(string: "dwoagent-live://topic/" + token) }
  }
}
