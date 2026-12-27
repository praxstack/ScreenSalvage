import Cocoa

let options = LaunchOptions(arguments: CommandLine.arguments)

if options.probe {
    Probe.run()
    exit(0)
}
if options.probeStream {
    Probe.stillStream()
    exit(0)
}
if let seconds = options.probeSpare {
    Probe.spareDisplay(seconds: seconds, sibling: options.sibling)
    exit(0)
}
if options.probeVirtual {
    Probe.virtualModes()
    exit(0)
}

if let action = options.login {
    exit(LoginAgent.command(action))
}

let application = NSApplication.shared
let delegate = AppDelegate(options: options)
application.delegate = delegate
// A menu bar app: no Dock icon, no app menu.
application.setActivationPolicy(.accessory)
application.run()
