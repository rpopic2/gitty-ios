import Foundation

/// How far each project's feed was read, its read branches and its bookmarks, the same on your devices:
/// they're settings here, copied through iCloud's key-value storage. Without the iCloud capability, or
/// signed out of iCloud, they stay on the device.
@MainActor
enum CloudSync {
    private static let cloud = NSUbiquitousKeyValueStore.default

    static func start() {
        NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                               object: cloud, queue: .main) { note in
            let keys = note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
            // Later, what comes is newer than what's here.
            let isFirst = note.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int != NSUbiquitousKeyValueStoreServerChange
            MainActor.assumeIsolated { take(keys, isFirst: isFirst) }
        }
        cloud.synchronize()
        for (key, value) in UserDefaults.standard.dictionaryRepresentation()
        where isSynced(key) && cloud.object(forKey: cloudKey(key)) == nil {
            send(value, for: key)
        }
    }

    static func save(_ value: Any?, forKey key: String) {
        UserDefaults.standard.set(value, forKey: key)
        if let value, isSynced(key) { send(value, for: key) }
    }

    static func remove(_ key: String) {
        UserDefaults.standard.removeObject(forKey: key)
        if isSynced(key) { cloud.removeObject(forKey: cloudKey(key)) }
    }

    /// A local folder's are only this device's.
    private static func isSynced(_ key: String) -> Bool {
        let parts = key.split(separator: ":", maxSplits: 1)
        return parts.count == 2 && !parts[1].hasPrefix("local/")
            && ["feedPlace", "feedSeen", "feedSuggested", "feedExplored", "feedPages", "readRefs", "flaggedBranches"]
                .contains(parts[0])
    }

    /// iCloud's keys have 64 bytes at most: the whole one is in the value.
    private static func cloudKey(_ key: String) -> String {
        String(CodeSymbol.fileHash(key), radix: 16)
    }

    private static func send(_ value: Any, for key: String) {
        cloud.set([key: value], forKey: cloudKey(key))
    }

    /// The screens open now keep what they show, but for the bookmarks and the read branches.
    private static func take(_ cloudKeys: [String], isFirst: Bool) {
        for cloudKey in cloudKeys {
            guard let (key, theirs) = cloud.dictionary(forKey: cloudKey)?.first, isSynced(key) else { continue }
            let both = merged(UserDefaults.standard.object(forKey: key), theirs, key: key, isFirst: isFirst)
            UserDefaults.standard.set(both, forKey: key)
            // What only this device had.
            if !isSame(both, theirs) { send(both, for: key) }
        }
        ProjectBranches.reloadSaved()
    }

    /// The furthest read on either; one's latest bookmarks.
    private static func merged(_ ours: Any?, _ theirs: Any, key: String, isFirst: Bool) -> Any {
        switch (ours, theirs) {
        case (let ours as Date, let theirs as Date):
            return max(ours, theirs)
        case (let ours as [String], let theirs as [String]):
            if key.hasPrefix("flaggedBranches:"), !isFirst { return theirs }
            return Array(Set(ours).union(theirs))
        case (let ours as [String: Date], let theirs as [String: Date]):
            return ours.merging(theirs, uniquingKeysWith: min)
        case (let ours as [String: Int], let theirs as [String: Int]):
            return ours.merging(theirs, uniquingKeysWith: max)
        case (let ours as [String: String], let theirs as [String: String]):
            return ours.merging(theirs) { $1 }
        default:
            return theirs
        }
    }

    /// Lists are in no order.
    private static func isSame(_ one: Any, _ other: Any) -> Bool {
        if let one = one as? [String], let other = other as? [String] { return Set(one) == Set(other) }
        return (one as? NSObject) == (other as? NSObject)
    }
}
