import Foundation

/// Whether `url` is kept out of backups.
///
/// On the Mac this reads the attribute that Time Machine checks, which `isExcludedFromBackup`
/// writes. Reading `isExcludedFromBackup` back from inside the App Sandbox asks Time Machine's
/// daemon over XPC instead, and where that service is unavailable, as on CI's virtual machines,
/// the answer is false even though the attribute is set.
func isExcludedFromBackup(_ url: URL) throws -> Bool {
    #if os(macOS)
    return timeMachineExclusion(of: url) != nil
    #else
    return try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup ?? false
    #endif
}

#if os(macOS)
/// The sticky exclusion Time Machine honours, `com.apple.backupd` once set, or nil.
func timeMachineExclusion(of url: URL) -> String? {
    let name = "com.apple.metadata:com_apple_backup_excludeItem"
    let size = getxattr(url.path, name, nil, 0, 0, 0)
    guard size > 0 else { return nil }
    var data = Data(count: size)
    let read = data.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, 0) }
    guard read == size else { return nil }
    return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? String
}
#endif
