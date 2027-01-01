// Adapted from Swipterm's Shared/AppEntitlements.swift, Copyright (C) 2026 nekohasekai, GPLv3 or later.
// Changed for EXCode on 2027-01-01. See ThirdParty/SwiptermKit/NOTICE.md.

import Darwin
import Foundation

/// What this install was actually signed with, which can be less than EXCode asks for: a free Apple account, or a
/// certificate whose profile leaves them out, doesn't get Apple's memory permissions.
nonisolated enum AppEntitlements {
    /// Both memory permissions. Without them each program in macOS gets far less, and Claude Code can't start.
    static let hasFullMemory = ["increased-memory-limit", "extended-virtual-addressing"]
        .allSatisfy { value(for: "com.apple.developer.kernel.\($0)") as? Bool == true }

    static func value(for name: String) -> Any? {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let createSymbol = dlsym(rtldDefault, "SecTaskCreateFromSelf"),
              let copySymbol = dlsym(rtldDefault, "SecTaskCopyValueForEntitlement")
        else { return nil }
        typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
        typealias Copy = @convention(c) (CFTypeRef, CFString, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFTypeRef>?
        let create = unsafeBitCast(createSymbol, to: Create.self)
        let copy = unsafeBitCast(copySymbol, to: Copy.self)
        guard let task = create(nil)?.takeRetainedValue() else { return nil }
        return copy(task, name as CFString, nil)?.takeRetainedValue()
    }
}
