import Foundation

do {
    // LaunchServices may add a process serial number argument.
    let options = try Options(CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-psn") })
    if options.help {
        print(Options.usage, terminator: "")
    } else if options.headless {
        try runHeadless(options)
    } else {
        #if os(macOS)
        try runWindow(options)
        #endif
    }
} catch {
    FileHandle.standardError.write(Data("BaekARApp: \(error)\n\(error is UsageError ? "Run with --help for the options.\n" : "")".utf8))
    exit(error is UsageError ? 2 : 1)
}
