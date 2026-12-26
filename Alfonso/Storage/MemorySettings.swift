import Foundation

/// Settings that are only in memory: they are written to no file, and go when
/// the object goes.
///
/// A subclass, because the stores take a `UserDefaults`. It replaces every
/// method that reads or writes, so none of them reaches the real settings, and
/// tells about a change the way `UserDefaults` does: through
/// `didChangeNotification`, and to whoever observes the key.
final class MemorySettings: UserDefaults {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private var registered: [String: Any] = [:]
    private var domains: [String: [String: Any]] = [:]

    /// The superclass needs a suite. Nothing is ever written to this one, and
    /// its name belongs to no other settings, should a method be missed here.
    init() {
        super.init(suiteName: "io.cortexkit.alfonso.memory.\(UUID().uuidString)")!
    }

    private func change(_ key: String, to value: Any?) {
        willChangeValue(forKey: key)
        lock.withLock { values[key] = value }
        didChangeValue(forKey: key)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
    }

    private func text(_ value: Any?) -> String? {
        value as? String ?? (value as? NSNumber)?.stringValue
    }

    /// Text counts as a number too, which is how a launch argument arrives.
    private func number(_ key: String) -> NSNumber? {
        let value = object(forKey: key)
        if let value = value as? NSNumber { return value }
        guard let value = value as? NSString else { return nil }
        return NSNumber(value: value.doubleValue)
    }

    // MARK: Reading

    override func object(forKey defaultName: String) -> Any? {
        lock.withLock { values[defaultName] ?? registered[defaultName] }
    }

    override func string(forKey defaultName: String) -> String? { text(object(forKey: defaultName)) }
    override func array(forKey defaultName: String) -> [Any]? { object(forKey: defaultName) as? [Any] }
    override func dictionary(forKey defaultName: String) -> [String: Any]? { object(forKey: defaultName) as? [String: Any] }
    override func data(forKey defaultName: String) -> Data? { object(forKey: defaultName) as? Data }
    override func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
    override func integer(forKey defaultName: String) -> Int { number(defaultName)?.intValue ?? 0 }
    override func float(forKey defaultName: String) -> Float { number(defaultName)?.floatValue ?? 0 }
    override func double(forKey defaultName: String) -> Double { number(defaultName)?.doubleValue ?? 0 }

    override func bool(forKey defaultName: String) -> Bool {
        let value = object(forKey: defaultName)
        return (value as? NSNumber)?.boolValue ?? (value as? NSString)?.boolValue ?? false
    }

    override func url(forKey defaultName: String) -> URL? {
        let value = object(forKey: defaultName)
        return value as? URL ?? (value as? String).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    }

    override func value(forKey key: String) -> Any? { object(forKey: key) }

    override func dictionaryRepresentation() -> [String: Any] {
        lock.withLock { registered.merging(values) { _, set in set } }
    }

    // MARK: Writing

    override func set(_ value: Any?, forKey defaultName: String) { change(defaultName, to: value) }
    override func set(_ value: Int, forKey defaultName: String) { change(defaultName, to: value) }
    override func set(_ value: Float, forKey defaultName: String) { change(defaultName, to: value) }
    override func set(_ value: Double, forKey defaultName: String) { change(defaultName, to: value) }
    override func set(_ value: Bool, forKey defaultName: String) { change(defaultName, to: value) }
    override func set(_ url: URL?, forKey defaultName: String) { change(defaultName, to: url) }
    override func setValue(_ value: Any?, forKey key: String) { change(key, to: value) }
    override func removeObject(forKey defaultName: String) { change(defaultName, to: nil) }

    /// What a key answers until it is set, and again once it is removed.
    override func register(defaults registrationDictionary: [String: Any]) {
        let keys = Array(registrationDictionary.keys)
        keys.forEach(willChangeValue(forKey:))
        lock.withLock { registered.merge(registrationDictionary) { _, new in new } }
        keys.forEach(didChangeValue(forKey:))
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
    }

    override func synchronize() -> Bool { true }

    // MARK: Whole domains

    override func persistentDomain(forName domainName: String) -> [String: Any]? { lock.withLock { domains[domainName] } }
    override func setPersistentDomain(_ domain: [String: Any], forName domainName: String) {
        lock.withLock { domains[domainName] = domain }
    }
    override func removePersistentDomain(forName domainName: String) {
        lock.withLock { domains[domainName] = nil }
    }
    override var volatileDomainNames: [String] { [] }
    override func volatileDomain(forName domainName: String) -> [String: Any] { [:] }
    override func setVolatileDomain(_ domain: [String: Any], forName domainName: String) {}
    override func removeVolatileDomain(forName domainName: String) {}
    override func addSuite(named suiteName: String) {}
    override func removeSuite(named suiteName: String) {}
    override func objectIsForced(forKey key: String) -> Bool { false }
    override func objectIsForced(forKey key: String, inDomain domain: String) -> Bool { false }
}
