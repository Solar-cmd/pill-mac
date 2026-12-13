import AppKit

signal(SIGPIPE, SIG_IGN)   // a child process exiting early must never kill Pill
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // no Dock icon (also LSUIElement in Info.plist)
app.run()
