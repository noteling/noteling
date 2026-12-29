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
}

extension SheetReading where Element == AXUIElement {
    static var live: Self { Self(element: AX.element, string: AX.string, same: { CFEqual($0, $1) }) }
}
