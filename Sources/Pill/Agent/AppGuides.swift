import Foundation

/// Short notes on using particular apps, keyed by bundle ID: what works there and what doesn't,
/// learned from the app's real interface (`--appmap`) and tasks that failed. The task's opening
/// context includes the guide for its app, and the app tool's result includes it when Claude
/// moves into another app that has one. Each stays under `maxLength` characters.
enum AppGuides {
    static let maxLength = 1200

    /// Cra (an Arc-style browser on Chromium). Its sidebar's tab rows have no press action, and
    /// the user may hide the sidebar; only the showing tab's page is in the tree; the command bar
    /// is a separate floating panel.
    static let cra = """
        Cra is an Arc-style browser (Chromium):
        - Open a site: key cmd+t (or menu "File > New Tab…"), type the URL or search into the command bar, key return.
        - Edit or reload the current tab's address: cmd+l (menu "File > Open Command Bar").
        - Switch tabs: cmd+t, type part of the tab's title, click its "Switch to Tab" row (or key return when it's the first row). Or menu "Tabs > Next Tab" / "Tabs > Previous Tab". Never click the sidebar's tab rows: they can't be pressed, and the sidebar may be hidden.
        - Spaces: menu "Spaces > <name>", or ctrl+1 … ctrl+4.
        - Only the showing tab is readable: switch to a tab first, then observe (with query on long pages).
        - Back / forward: cmd+[ / cmd+] (menu "Archive > Go Back" / "Go Forward").
        - The command bar is a floating panel: observe shows it as a popup over your window.
        - Google Docs: click into the document body, then type.
        """

    /// Chrome, Brave, Arc, Edge.
    static let chromium = """
        This is a Chromium browser:
        - cmd+l puts the caret in the address bar; type the URL or search, then key return.
        - cmd+t opens a new tab.
        - Only the showing tab's page is readable: switch to a tab first, then observe (with query on long pages).
        - Switch tabs with the menu tool, e.g. menu "Tab > Select Next Tab" in Chrome (menu list with filter "tab" shows this browser's names).
        """

    static let guides: [String: String] = [
        "dk.kildahl.cra": cra,
        "com.google.Chrome": chromium,
        "com.brave.Browser": chromium,
        "company.thebrowser.Browser": chromium,
        "com.microsoft.edgemac": chromium,
    ]

    /// The guide for an app, if it has one.
    static func guide(for bundleID: String?) -> String? {
        bundleID.flatMap { guides[$0] }
    }
}
