import AppKit

Snapshot.runIfRequested()   // offscreen check; exits if requested

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // menu bar only (LSUIElement)
app.run()
