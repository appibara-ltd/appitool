// Imports only the C library: `@preconcurrency` has no effect on a file that imports Foundation first, and Swift 6
// rejects Glibc's mutable `stdout` global without it.
#if canImport(Glibc)
@preconcurrency import Glibc
#elseif canImport(Musl)
@preconcurrency import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// Controls how stdout is buffered.
enum StdoutBuffering {
    /// Line-buffers stdout. When stdout is a pipe (CI logs, `| tee`), libc buffers it in 4 KB blocks, so progress
    /// lines would only appear once a later step fills the buffer. A terminal is already line-buffered.
    static func lineBuffer() {
        setvbuf(stdout, nil, _IOLBF, 0)
    }
}
