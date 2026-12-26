import SwiftUI
import ZirconiaEditor

struct GridInput: UIViewRepresentable {
    let grid: GridSession
    func makeUIView(context: Context) -> CellTextField { CellTextField(grid: grid) }
    func updateUIView(_ field: CellTextField, context: Context) {
        if field.markedTextRange == nil, grid.draft != field.text { field.text = grid.draft }
        field.placeholder = grid.selectedArea == nil ? "Name" : "Value or formula"
        let focus = grid.focus
        let select = grid.selectAll
        if focus != field.isFirstResponder || select {
            DispatchQueue.main.async {
                if grid.focus {
                    if !field.isFirstResponder { field.becomeFirstResponder() }
                    if grid.selectAll {
                        field.selectAll(nil)
                        grid.selectAll = false
                    }
                } else if field.isFirstResponder {
                    field.resignFirstResponder()
                }
            }
        }
    }
}

final class CellTextField: UITextField, UITextFieldDelegate {
    let grid: GridSession
    init(grid: GridSession) {
        self.grid = grid
        super.init(frame: .zero)
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        autocorrectionType = .no
        autocapitalizationType = .none
        smartDashesType = .no
        smartQuotesType = .no
        smartInsertDeleteType = .no
        accessibilityLabel = "Name, value or formula"
        accessibilityIdentifier = "grid.value"
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        delegate = self
        addTarget(self, action: #selector(changeDraft), for: .editingChanged)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func changeDraft() {
        if markedTextRange == nil { grid.draft = text ?? "" }
    }
    func textFieldDidBeginEditing(_ textField: UITextField) { grid.focus = true }
    func textFieldDidEndEditing(_ textField: UITextField) { grid.focus = false }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        changeDraft()
        grid.advance(.enter)
        return false
    }
    override var keyCommands: [UIKeyCommand]? {
        let next = UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(traverse))
        let previous = UIKeyCommand(input: "\t", modifierFlags: [.shift], action: #selector(traverse))
        let cancel = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(discard))
        for key in [next, previous, cancel] { key.wantsPriorityOverSystemBehavior = true }
        return [next, previous, cancel]
    }
    @objc private func traverse(_ command: UIKeyCommand) {
        guard markedTextRange == nil else { return }
        changeDraft()
        grid.advance(command.modifierFlags.contains(.shift) ? .backtab : .tab)
    }
    @objc private func discard() { grid.cancel() }
}
