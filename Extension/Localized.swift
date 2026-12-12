import Foundation

/// The extension is its own module, so it carries its own `L` (two `L` symbols
/// cannot share one module). Keys are the English text.
func L(_ key: String) -> String {
    NSLocalizedString(key, tableName: nil, bundle: .main, value: key, comment: "")
}
