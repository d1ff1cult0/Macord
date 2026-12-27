import AppKit

// Asks malloc to pack things tightly, which saves about a quarter of the app's memory. It only looks
// at this when a process starts. Info.plist sets it too, so normally there's nothing to do here.
if getenv("MallocSpaceEfficient") == nil, let path = Bundle.main.executablePath {
    setenv("MallocSpaceEfficient", "1", 1)
    var args = CommandLine.arguments.map { strdup($0) } + [nil]
    execv(path, &args)
}

#if DEBUG
if CommandLine.arguments.contains("--selftest") { SelfTest.run() }
#endif

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.delegate = AppDelegate.shared
app.run()
