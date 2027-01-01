import Darwin
import Foundation

/// What a Mac calls itself in the list of devices: "MacBook Pro (M4 Pro)". The app's code is that of the iPhone, which only
/// knows the names of iPhones and iPads and would introduce a Mac as a simulator.
public enum GGMacModel {
    public static let name: String? = {
        guard GGCore.isMac else { return nil }
        let chip = GGMacModel.sysctl("machdep.cpu.brand_string").map { $0.replacingOccurrences(of: "Apple ", with: "") }
        // "MacBook Pro (16-inch, Nov 2024)"
        let family = GGMacModel.productName()?.components(separatedBy: " (").first
        return GGMacModel.compose(family: family, chip: chip)
    }()

    static func compose(family: String?, chip: String?) -> String {
        let family = family.flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
        guard let chip, !chip.isEmpty else { return family }
        return family + " (" + chip + ")"
    }

    private static func sysctl(_ key: String) -> String? {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }

    /// The marketing name is in the device tree only. IOKit is a public framework of macOS that an app built with the SDK of
    /// the iPhone can't link, so it is asked for at run time.
    private static func productName() -> String? {
        typealias FromPath = @convention(c) (UInt32, UnsafePointer<CChar>) -> UInt32
        typealias Property = @convention(c) (UInt32, CFString, CFAllocator?, UInt32) -> Unmanaged<CFTypeRef>?
        typealias Release = @convention(c) (UInt32) -> Int32
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let fromPath = dlsym(library, "IORegistryEntryFromPath"),
              let property = dlsym(library, "IORegistryEntryCreateCFProperty"),
              let release = dlsym(library, "IOObjectRelease") else { return nil }
        let entry = unsafeBitCast(fromPath, to: FromPath.self)(0, "IODeviceTree:/product")
        guard entry != 0 else { return nil }
        defer { _ = unsafeBitCast(release, to: Release.self)(entry) }
        guard let value = unsafeBitCast(property, to: Property.self)(entry, "product-name" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let data = value as? Data else { return nil }
        return String(decoding: data.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}
