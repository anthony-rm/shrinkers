import Foundation
import ShrinkersCore

/// Builds and parses the small AppleScript snippets used to read and restore
/// title, caption and keywords through Photos. Kept separate from the runner
/// so escaping and delimiters are unit-testable without touching Photos.
public enum PhotosScriptCodec {
    public static let fieldSeparator = "\u{1E}"
    public static let keywordSeparator = "\u{1F}"

    public static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    /// An AppleScript string expression, concatenating physical lines with
    /// `(ASCII character 10)` because AppleScript literals cannot hold a raw
    /// newline.
    static func stringLiteral(_ value: String) -> String {
        let lines = escape(value).components(separatedBy: "\n")
        if lines.count == 1 { return "\"\(lines[0])\"" }
        var pieces: [String] = []
        for (index, line) in lines.enumerated() {
            if index > 0 { pieces.append("(ASCII character 10)") }
            pieces.append("\"\(line)\"")
        }
        return pieces.joined(separator: " & ")
    }

    static func keywordListLiteral(_ keywords: [String]) -> String {
        "{" + keywords.map { "\"\(escape($0))\"" }.joined(separator: ", ") + "}"
    }

    public static func readScript(identifier: String) -> String {
        let id = escape(identifier)
        return """
        set AppleScript's text item delimiters to ""
        with timeout of 30 seconds
            tell application "Photos"
                set mi to first media item whose id is "\(id)"
                set t to ""
                try
                    set t to (name of mi) as text
                end try
                if t is "missing value" then set t to ""
                set c to ""
                try
                    set c to (description of mi) as text
                end try
                if c is "missing value" then set c to ""
                set kwList to {}
                try
                    set kwList to keywords of mi
                end try
                if kwList is missing value then set kwList to {}
                set AppleScript's text item delimiters to (ASCII character 31)
                set kws to kwList as text
                set AppleScript's text item delimiters to ""
                return t & (ASCII character 30) & c & (ASCII character 30) & kws
            end tell
        end timeout
        """
    }

    public static func writeScript(metadata: PhotosScriptMetadata, identifier: String) -> String {
        let id = escape(identifier)
        return """
        with timeout of 30 seconds
            tell application "Photos"
                set mi to first media item whose id is "\(id)"
                set name of mi to \(stringLiteral(metadata.title))
                set description of mi to \(stringLiteral(metadata.caption))
                set keywords of mi to \(keywordListLiteral(metadata.keywords))
            end tell
        end timeout
        """
    }

    public static func parseReadOutput(_ output: String) -> PhotosScriptMetadata {
        var trimmed = output
        if trimmed.hasSuffix("\n") { trimmed.removeLast() }
        let fields = trimmed.components(separatedBy: fieldSeparator)
        let title = clean(fields.count > 0 ? fields[0] : "")
        let caption = clean(fields.count > 1 ? fields[1] : "")
        let rawKeywords = fields.count > 2 ? fields[2] : ""
        let keywords = rawKeywords
            .components(separatedBy: keywordSeparator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "missing value" }
        return PhotosScriptMetadata(title: title, caption: caption, keywords: keywords)
    }

    private static func clean(_ value: String) -> String {
        value == "missing value" ? "" : value
    }
}

public enum PhotosScriptingError: Error, LocalizedError, Equatable {
    case denied
    case itemNotFound
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .denied:
            return localized("Shrinkers isn't allowed to control Photos. Allow it in System Settings › Privacy & Security › Automation.")
        case .itemNotFound:
            return localized("The item wasn't found in Photos.")
        case .failed(let message):
            return message
        }
    }
}

/// Runs the snippets through `osascript`. Every call happens off the main
/// thread; the first call triggers macOS's Automation permission prompt for
/// controlling Photos.
public struct PhotosAppleScriptBridge: PhotosScripting {
    public init() {}

    public func readMetadata(identifier: String) async throws -> PhotosScriptMetadata {
        let script = PhotosScriptCodec.readScript(identifier: identifier)
        let output = try await Self.run(script: script)
        return PhotosScriptCodec.parseReadOutput(output)
    }

    public func applyMetadata(_ metadata: PhotosScriptMetadata, to identifier: String) async throws {
        let script = PhotosScriptCodec.writeScript(metadata: metadata, identifier: identifier)
        _ = try await Self.run(script: script)
    }

    private static func run(script: String) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script]
            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr
            do {
                try process.run()
            } catch {
                throw PhotosScriptingError.failed(localized("Photos automation couldn't start."))
            }
            process.waitUntilExit()
            let outputData = stdout.fileHandleForReading.readDataToEndOfFile()
            let errorData = stderr.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: outputData, encoding: .utf8) ?? ""
            let errorText = String(data: errorData, encoding: .utf8) ?? ""
            guard process.terminationStatus == 0 else {
                throw Self.classify(errorText)
            }
            return output
        }.value
    }

    static func classify(_ errorText: String) -> PhotosScriptingError {
        if errorText.contains("-1743") || errorText.localizedCaseInsensitiveContains("not authorized") {
            return .denied
        }
        if errorText.contains("-1728") || errorText.localizedCaseInsensitiveContains("can't get") {
            return .itemNotFound
        }
        let lines = errorText.split(whereSeparator: \.isNewline).map(String.init)
        let message = lines.last?.trimmingCharacters(in: .whitespaces) ?? ""
        return .failed(message.isEmpty ? localized("Photos automation failed.") : message)
    }
}
