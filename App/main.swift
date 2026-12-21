import AppKit

// Claude Code runs the status line mode after every reply, so handle it before loading any UI.
if CommandLine.arguments.dropFirst().first == "--statusline" { Statusline.run(CommandLine.arguments) }

// Top-level code runs on the main thread; tell the compiler so.
MainActor.assumeIsolated {
    TallyFont.register()
    if CLI.handle(CommandLine.arguments) { exit(0) }
    TallyApp.main()
}
