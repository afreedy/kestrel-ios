import Contacts
import Foundation

/// Names from Contacts, so that Kestrel writes them right. Off until the owner turns
/// it on. They are only compared with what was heard, here on this device.
enum PeopleNames {
    static let key = "hearContacts"
    static var on: Bool { UserDefaults.standard.bool(forKey: key) && CNContactStore.authorizationStatus(for: .contacts) != .denied }

    /// Asks the first time. False when the owner said no, now or earlier.
    static func allow() async -> Bool { (try? await CNContactStore().requestAccess(for: .contacts)) ?? false }

    /// First names, and first with last. Reading them takes a moment.
    static func all() async -> [String] {
        guard on else { return [] }
        return await Task.detached(priority: .utility) {
            let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey] as [CNKeyDescriptor]
            var out = [String]()
            try? CNContactStore().enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { person, stop in
                let first = person.givenName, last = person.familyName
                if !first.isEmpty { out.append(first); if !last.isEmpty { out.append("\(first) \(last)") } }
                if !person.nickname.isEmpty { out.append(person.nickname) }
                if out.count > 2000 { stop.pointee = true }
            }
            return out
        }.value
    }
}
