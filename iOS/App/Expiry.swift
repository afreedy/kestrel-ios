import Foundation
#if canImport(UserNotifications) && os(iOS)
import UserNotifications
#endif

/// A copy signed with a free Apple account stops opening after seven days. iOS
/// doesn't warn about it, so Kestrel does, the day before.
enum Expiry {
    /// The dates in the profile a copy was signed with. None in one from the App Store.
    static func date(in profile: Data) -> Date? {
        // A signed envelope around an ordinary property list.
        guard let start = profile.range(of: Data("<?xml".utf8)), let end = profile.range(of: Data("</plist>".utf8), in: start.lowerBound..<profile.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: profile[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
              let made = plist["CreationDate"] as? Date, let over = plist["ExpirationDate"] as? Date,
              over.timeIntervalSince(made) < 9 * 86400 else { return nil }
        return over
    }
    static let own: Date? = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision").flatMap { try? Data(contentsOf: $0) }.flatMap(date)
    /// When to say so: a day before, or nothing once that has passed.
    static func reminder(for over: Date, now: Date = .now) -> Date? {
        let at = over.addingTimeInterval(-86400)
        return at > now ? at : nil
    }

    #if canImport(UserNotifications) && os(iOS)
    private static let id = "kestrel-expiry"
    /// Replaces the one from before, which belonged to the last signing.
    static func remind() {
        let center = UNUserNotificationCenter.current()
        guard let own, let at = reminder(for: own) else { return center.removePendingNotificationRequests(withIdentifiers: [id]) }
        let content = UNMutableNotificationContent()
        content.title = "Renew Kestrel"
        content.body = "This copy stops opening \(own.formatted(.dateTime.weekday(.wide).hour().minute())). Install it again from your computer before then. Your settings stay."
        let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at)
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))) { _ in }
    }
    #endif
}
