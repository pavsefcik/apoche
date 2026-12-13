import AppKit

/// The blank text formats in the menu-bar “New File” submenu.
///
/// Deliberately text-only: `.docx`, `.xlsx` and friends are ZIP packages, so an
/// empty file with one of those extensions is not a document any app can open.
/// Markdown and plain text are the everyday case; RTF and CSV are the two that
/// also open straight in TextEdit, Word, Numbers and Excel.
enum NewFileType: CaseIterable {
    case markdown
    case plainText
    case richText
    case csv

    var title: String {
        switch self {
        case .markdown: return L("Markdown")
        case .plainText: return L("Plain Text")
        case .richText: return L("Rich Text")
        case .csv: return L("CSV")
        }
    }

    var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .plainText: return "txt"
        case .richText: return "rtf"
        case .csv: return "csv"
        }
    }

    /// Rebuilds the type from the URL the Finder extension sends over. The
    /// extension is sandboxed and cannot write the file itself, so it hands
    /// the format over by extension.
    init?(fileExtension: String) {
        guard let type = Self.allCases.first(where: {
            $0.fileExtension == fileExtension.lowercased()
        }) else { return nil }
        self = type
    }

    /// The label the picker shows.
    var menuTitle: String {
        "\(title) (.\(fileExtension))"
    }

    /// The SF Symbol the picker shows next to the format.
    var symbol: String {
        switch self {
        case .markdown: return "doc.text"
        case .plainText: return "doc.plaintext"
        case .richText: return "doc.richtext"
        case .csv: return "tablecells"
        }
    }

    /// The bare letter that picks the format while the picker menu is open.
    var keyLetter: String {
        switch self {
        case .markdown: return "m"
        case .plainText: return "p"
        case .richText: return "r"
        case .csv: return "c"
        }
    }

    /// Zero bytes for the text formats; a valid empty RTF document for `.rtf`,
    /// because an empty file would not open in TextEdit either.
    var contents: Data {
        guard self == .richText else { return Data() }

        let empty = NSAttributedString(string: "")
        return (try? empty.data(
            from: NSRange(location: 0, length: 0),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        )) ?? Data()
    }
}
