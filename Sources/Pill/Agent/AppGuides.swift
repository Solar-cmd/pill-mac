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
        - Which tab is showing: the window's title is the showing tab's title (observe gives it as showing_tab).
        - Switch tabs: tab action "switch" with part of the title (it steps Tabs > Next Tab in the background). tab action "list" names them all. Never click the sidebar's tab rows or Chromium's hidden tab buttons: they don't switch tabs.
        - Open a site in a new tab: key cmd+t, type the URL or search into the "Search or Enter URL…" field, key return.
        - Change the current tab's address: key cmd+l, type, key return. Escape closes the field.
        - Only the showing tab is readable: switch to it first, then observe (with query on long pages).
        - Spaces: menu "Spaces > <name>", or ctrl+1 … ctrl+4.
        - Back / forward: cmd+[ / cmd+].
        - Google Docs: click into the document body, then type.
        """

    /// Chrome, Brave, Arc, Edge.
    static let chromium = """
        This is a Chromium browser:
        - cmd+l puts the caret in the address bar; type the URL or search, then key return.
        - cmd+t opens a new tab.
        - Only the showing tab's page is readable: switch to a tab first, then observe (with query on long pages).
        - Which tab is showing: the window's title (observe gives it as showing_tab).
        - Switch tabs with the tab tool (action "switch" with part of the title); tab action "list" names them all.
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
