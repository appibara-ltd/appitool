import Foundation

/// Reads and writes CSV files as spreadsheet apps do (RFC 4180, and `;` as separator).
enum CSV {
    struct ParseError: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    static func escape(_ field: String) -> String {
        // Compared as scalars: "\r\n" is one Character, so `contains("\n")` would miss it.
        guard field.unicodeScalars.contains(where: { ",\"\n\r".unicodeScalars.contains($0) }) else { return field }
        return "\"\(field.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    static func line(_ fields: [String]) -> String { fields.map(escape).joined(separator: ",") }

    /// The rows of a file, with every row at the index a spreadsheet app shows it (from 0; empty rows stay).
    static func rows(_ data: Data) throws -> [[String]] {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        // UTF-16 text has NUL bytes, which are valid UTF-8 but never part of a CSV file.
        guard !bytes.contains(0), let text = String(data: Data(bytes), encoding: .utf8) else {
            throw ParseError(message: "The file is not UTF-8.")
        }
        // Excel separates with ';' where the comma is the decimal separator. Column names have neither.
        let header = text.unicodeScalars.prefix { $0 != "\n" && $0 != "\r" }
        let separator: Unicode.Scalar = header.contains(";") && !header.contains(",") ? ";" : ","
        return try parse(text, separator: separator)
    }

    private static func parse(_ text: String, separator: Unicode.Scalar) throws -> [[String]] {
        let scalars = Array(text.unicodeScalars)
        var rows: [[String]] = []
        var row: [String] = []
        var cell = String.UnicodeScalarView()
        var index = 0

        func endRow() {
            row.append(String(cell))
            cell = .init()
            rows.append(row)
            row = []
        }

        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\"", cell.isEmpty {
                let startRow = rows.count + 1
                index += 1
                var isClosed = false
                while index < scalars.count {
                    if scalars[index] == "\"" {
                        guard index + 1 < scalars.count, scalars[index + 1] == "\"" else { isClosed = true; break }
                        index += 1
                    }
                    cell.append(scalars[index])
                    index += 1
                }
                guard isClosed else { throw ParseError(message: "Row \(startRow): a quoted cell has no closing quote.") }
                index += 1
                if index < scalars.count, scalars[index] != separator, scalars[index] != "\n", scalars[index] != "\r" {
                    throw ParseError(message: "Row \(startRow): there is text after a closing quote. Quotes inside a cell must be doubled.")
                }
                // The cell is complete; without this an empty quoted cell would look unstarted.
                if index < scalars.count, scalars[index] == separator {
                    row.append(String(cell))
                    cell = .init()
                    index += 1
                    if index == scalars.count { endRow() }
                } else {
                    endRow()
                    if index < scalars.count { index += scalars[index] == "\r" && index + 1 < scalars.count && scalars[index + 1] == "\n" ? 2 : 1 }
                }
                continue
            }
            switch scalar {
            case separator:
                row.append(String(cell))
                cell = .init()
                if index + 1 == scalars.count { endRow() }
            case "\n", "\r":
                endRow()
                if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" { index += 1 }
            default:
                cell.append(scalar)
                if index + 1 == scalars.count { endRow() }
            }
            index += 1
        }
        return rows
    }
}
