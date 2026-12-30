import Foundation
import UserNotifications

/// What became of the changes he asked for, so that the phone can tell him by itself. A free Apple ID gets no push
/// messages, so the app asks the cloud now and then. That works for as long as it is running, also with the phone locked.
@MainActor
final class ChangeNews {
    struct Item: Equatable {
        let id: String
        let text: String
    }

    private static let heardKey = "changeNewsHeard"

    /// A change is being worked on, so it is worth asking often.
    private(set) var isWaiting = false
    /// Not told yet, oldest first.
    private(set) var unheard: [Item] = []

    private let cloud: Cloud
    private let store: UserDefaults
    private let post: @MainActor (Item, Bool) async -> Void

    init(cloud: Cloud = .shared, store: UserDefaults = .standard,
         post: @escaping @MainActor (Item, Bool) async -> Void = ChangeNews.notify) {
        self.cloud = cloud
        self.store = store
        self.post = post
    }

    /// He just asked for a change.
    func expect() { isWaiting = true }

    func check() async throws {
        let out = try await cloud.post("glasses", ["action": "news"])
        guard let list = out["news"] as? [[String: Any]] else { return }
        let items = list.compactMap { one -> Item? in
            guard let id = one["id"] as? String, let text = one["text"] as? String else { return nil }
            return Item(id: id, text: text)
        }
        isWaiting = (out["waiting"] as? Int ?? 0) > 0
        // The first time, what is already there is old: this app came with it.
        guard let heard = store.stringArray(forKey: Self.heardKey) else { return store.set(items.map(\.id), forKey: Self.heardKey) }
        unheard = items.filter { !heard.contains($0.id) }
    }

    /// The next thing to tell him. It counts as told from now on, also after the app was closed.
    func next() -> Item? {
        guard !unheard.isEmpty else { return nil }
        let item = unheard.removeFirst()
        store.set(Array(((store.stringArray(forKey: Self.heardKey) ?? []) + [item.id]).suffix(50)), forKey: Self.heardKey)
        return item
    }

    /// Leaves it on the lock screen too, with a sound if it isn't read out.
    func show(_ item: Item, sound: Bool) async { await post(item, sound) }

    static func notify(_ item: Item, sound: Bool) async {
        let content = UNMutableNotificationContent()
        content.title = "Your change"
        content.body = item.text
        if sound { content.sound = .default }
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "change-\(item.id)", content: content, trigger: nil))
    }
}
