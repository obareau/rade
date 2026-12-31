// SPDX-License-Identifier: GPL-3.0-only
import AppKit

let app = NSApplication.shared
let args = CommandLine.arguments
if let i = args.firstIndex(where: { $0.hasPrefix("--") }) {
    let a = Array(args[(i + 1)...])
    switch (args[i], a.count) {
    case ("--selftest", 1): exit(SelfTest.run(a[0]))
    case ("--essai", 2): exit(SelfTest.trial(a[0], Double(a[1]) ?? 10))
    case ("--selftest-hub", 1...): exit(SelfTest.hub(a))
    case ("--image", 2): exit(SelfTest.snapshot(a[0], a[1]))
    default: print("option inconnue : \(args[i])"); exit(2)
    }
}
let delegate = AppDelegate()
app.setActivationPolicy(.regular)
app.mainMenu = AppDelegate.menu(delegate)
app.delegate = delegate
app.run()
