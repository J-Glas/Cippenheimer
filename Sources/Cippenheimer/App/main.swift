import AppKit

// Install crash logging before AppKit starts creating windows or threads.
if !CommandLine.arguments.contains("--benchmark-drawer") && !CommandLine.arguments.contains("--e2e-test") {
    CrashReporter.install()
}

// Entry point for the accessory background application.
let application = NSApplication.shared
let appDelegate = AppDelegate()
application.delegate = appDelegate
application.setActivationPolicy(.accessory)
application.run()
