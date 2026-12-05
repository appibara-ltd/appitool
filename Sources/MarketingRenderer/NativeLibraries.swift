import CHarfBuzz
import CStb

/// Versions of the vendored native libraries.
enum NativeLibraries {
    static var harfBuzzVersion: String { String(cString: hb_version_string()) }
}
