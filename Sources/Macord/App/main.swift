import AppKit

#if DEBUG
if CommandLine.arguments.contains("--selftest") { SelfTest.run() }
#endif

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.delegate = AppDelegate.shared
app.run()
