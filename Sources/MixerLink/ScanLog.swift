#if DEBUG && canImport(os)
import os
#endif

/// Find Mixers' log (ShowRecorder #1471): which networks it chose and why, and what each search sent and read.
/// Debug builds only: in a Release build every call is empty, so no address reaches the log. On Linux there is no
/// `os`, and it is empty too. Never pass it a Mixer's name.
///
/// Read it with `log stream --level debug --predicate 'subsystem == "dev.ericdahl.ShowKit" AND category == "FindMixers"'`.
enum ScanLog {
    #if DEBUG && canImport(os)
    private static let logger = Logger(subsystem: "dev.ericdahl.ShowKit", category: "FindMixers")
    #endif

    /// What the search decided or did. Addresses are public: the log exists only in Debug builds.
    static func notice(_ message: @autoclosure () -> String) {
        #if DEBUG && canImport(os)
        let text = message()
        logger.notice("\(text, privacy: .public)")
        #endif
    }

    /// A system call that failed.
    static func error(_ message: @autoclosure () -> String) {
        #if DEBUG && canImport(os)
        let text = message()
        logger.error("\(text, privacy: .public)")
        #endif
    }
}
