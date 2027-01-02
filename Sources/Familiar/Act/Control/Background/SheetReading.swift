import ApplicationServices

/// Whether a control is in a sheet, and whether it is the default button there (#433).
/// For a control in a sheet, `AXWindow` is the window behind the sheet; `AXTopLevelUIElement` is the sheet itself, also
/// for a sheet on a sheet. Read from AppKit on macOS 26.6. An app that doesn't answer the second is asked for the first.
struct SheetReading<Element> {
    let element: (Element, String) -> Element?
    let string: (Element, String) -> String?
    let same: (Element, Element) -> Bool

    private func top(_ el: Element) -> Element? {
        element(el, kAXTopLevelUIElementAttribute) ?? element(el, kAXWindowAttribute)
    }

    func inSheet(_ el: Element) -> Bool { top(el).flatMap { string($0, kAXRoleAttribute) } == "AXSheet" }

    /// A sheet, or a window whose subrole says dialog.
    func inSheetOrDialog(_ el: Element) -> Bool {
        guard let top = top(el) else { return false }
        return string(top, kAXRoleAttribute) == "AXSheet"
            || ["AXDialog", "AXSystemDialog"].contains(string(top, kAXSubroleAttribute) ?? "")
    }

    func isDefaultButton(_ el: Element) -> Bool {
        top(el).flatMap { element($0, kAXDefaultButtonAttribute) }.map { same($0, el) } ?? false
    }

    // MARK: Open and Save panels

    /// By the identifier AppKit gives them, also when the app has set its own title (macOS 26.6, sandboxed or not).
    func isFilePanel(_ window: Element) -> Bool {
        ["open-panel", "save-panel"].contains(string(window, kAXIdentifierAttribute) ?? "")
    }

    func filePanel(around el: Element) -> IrreversibleGuard.FilePanelPlace? {
        guard let top = top(el) else { return nil }
        if isFilePanel(top) { return .inside }
        var node = top
        for _ in 0..<8 {
            guard string(node, kAXRoleAttribute) == "AXSheet", let under = element(node, kAXParentAttribute) else { return nil }
            if isFilePanel(under) {
                let cancel = element(top, kAXCancelButtonAttribute).map { same($0, el) } ?? false
                return cancel ? .cancelOnTop : .onTop
            }
            node = under
        }
        return nil
    }

    /// Whether an element, pressable or not, is in an Open or Save panel or in a sheet on top of one. Nil when its parents
    /// can't be read up to a window.
    func inFilePanel(_ el: Element) -> Bool? {
        var node = el
        for _ in 0..<500 {
            guard let role = string(node, kAXRoleAttribute) else { return nil }
            switch role {
            case "AXSheet", "AXWindow":
                if isFilePanel(node) { return true }
                if role == "AXWindow" { return false }
            case "AXApplication": return false
            default: break
            }
            guard let parent = element(node, kAXParentAttribute) else { return nil }
            node = parent
        }
        return nil
    }

    /// How the mouse loan's checks see a control (#493): an Open or Save panel counts as a sheet there, also one that is
    /// a window of its own. So its Save or Open button asks first, and Return in its name field gets that button's check.
    func onLoan(_ info: IrreversibleGuard.ElementInfo, of el: Element) -> (info: IrreversibleGuard.ElementInfo, inSheet: Bool) {
        var info = info
        info.filePanel = filePanel(around: el)
        return (info, inSheet(el) || info.filePanel != nil)
    }
}

extension SheetReading where Element == AXUIElement {
    static var live: Self { Self(element: AX.element, string: AX.string, same: { CFEqual($0, $1) }) }
}
