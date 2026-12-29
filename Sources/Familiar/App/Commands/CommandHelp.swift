import Foundation

/// `Noteling --help` or `-h` (#448). An option the program didn't know used to start the whole app, with its due jobs.
enum CommandHelp {
    /// The text to print, or nil when these arguments (without the program) don't ask for it. Asked for as the first
    /// argument, or as the one after a command: `--type --help`. Anywhere else it can be a value, such as text to type.
    static func answer(_ args: [String]) -> String? {
        let asksForHelp: (String?) -> Bool = { $0 == "--help" || $0 == "-h" }
        return asksForHelp(args.first) || args.count == 2 && asksForHelp(args.last) ? text : nil
    }

    static let text = """
    Noteling with no options starts the app. These commands run without it and then exit.

    For programs (one JSON object and an exit code)
      --read-page --json [--full]                 what is on the page in front
      --find NAME [--role R] --json               count the controls on it and find one by name
      --scroll-to-visible NAME [--role R]         scroll one named control into view
      --click NAME [--role R] --json --token T --prepare | --fire --expect PAGE,HIT
                                                  check one named control, then press it once
      --click-at X,Y --json --token T --prepare | --fire --expect PAGE,HIT
                                                  the same for the control at a point
      --type TEXT --into NAME --json --token T --prepare | --fire --expect PAGE,HIT
                                                  the same for typing into one named field
      --ensure STATE --profile zoom --json        read or set one meeting control
      --session                                   several of these commands, one JSON array per line on stdin

      Add --app BUNDLE (and --pid N) to read or act in another app than the browser. --ensure doesn't take them.

    By hand
      --read-page [--full]                        the same page as text
      --ask "QUESTION" [URL]                      one question to Claude; the answer is printed
      --find-step "LABEL" [--role R]              look for a control in the window in front
      --show-me PATH                              show a kept path on the screen
      --help, -h                                  this text

    Every option, exit code and token rule: docs/development/guide.md
    """
}
