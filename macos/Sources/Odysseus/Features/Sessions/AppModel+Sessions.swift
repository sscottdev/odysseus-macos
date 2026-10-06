import Foundation

extension AppModel {
    /// Web incognito toggle (ctrl+alt+i): flips the mode and starts a fresh chat in it.
    func toggleIncognito() {
        incognito.toggle()
        newChat()
        Toast.show(incognito ? "Incognito on: no history, no memory" : "Incognito off")
    }
}
