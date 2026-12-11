import Foundation

public enum Language: String, Sendable, CaseIterable, Equatable {
    case swift
    case typescript
    case javascript
    case python
    case rust
    case go
    case c
    case cpp
    case objc
    case java
    case kotlin
    case html
    case css
    case markdown
    case json
    case yaml
    case toml
    case shell
    case sql
    case ruby
    case php
    case xml
    case dockerfile
    case makefile
    case diff
    case plain

    public var displayName: String {
        switch self {
        case .swift: return "Swift"
        case .typescript: return "TypeScript"
        case .javascript: return "JavaScript"
        case .python: return "Python"
        case .rust: return "Rust"
        case .go: return "Go"
        case .c: return "C"
        case .cpp: return "C++"
        case .objc: return "Objective-C"
        case .java: return "Java"
        case .kotlin: return "Kotlin"
        case .html: return "HTML"
        case .css: return "CSS"
        case .markdown: return "Markdown"
        case .json: return "JSON"
        case .yaml: return "YAML"
        case .toml: return "TOML"
        case .shell: return "Shell"
        case .sql: return "SQL"
        case .ruby: return "Ruby"
        case .php: return "PHP"
        case .xml: return "XML"
        case .dockerfile: return "Dockerfile"
        case .makefile: return "Makefile"
        case .diff: return "Diff"
        case .plain: return "Plain Text"
        }
    }

    public static func detect(url: URL) -> Language {
        detect(filename: url.lastPathComponent)
    }

    public static func detect(filename: String) -> Language {
        let lower = filename.lowercased()
        switch lower {
        case "dockerfile", "containerfile": return .dockerfile
        case "makefile", "gnumakefile": return .makefile
        case ".gitignore", ".dockerignore", ".env", ".zshrc", ".bashrc", ".bash_profile", ".zprofile":
            return .shell
        case "podfile", "gemfile", "rakefile", "fastfile": return .ruby
        case "package.swift": return .swift
        default: break
        }
        if lower.hasPrefix("dockerfile.") { return .dockerfile }

        let ext = (filename as NSString).pathExtension.lowercased()
        return detect(extensionOrName: ext)
    }

    public static func detect(extensionOrName raw: String) -> Language {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch key {
        case "swift": return .swift
        case "ts", "tsx", "mts", "cts", "typescript": return .typescript
        case "js", "jsx", "mjs", "cjs", "javascript": return .javascript
        case "py", "pyi", "pyw", "python": return .python
        case "rs", "rust": return .rust
        case "go", "golang": return .go
        case "c", "h": return .c
        case "cc", "cpp", "cxx", "hpp", "hh", "hxx", "c++": return .cpp
        case "m", "mm", "objc", "objective-c": return .objc
        case "java": return .java
        case "kt", "kts", "kotlin": return .kotlin
        case "html", "htm", "xhtml": return .html
        case "svg", "xml", "plist", "entitlements", "xcconfig": return .xml
        case "css", "scss", "sass", "less": return .css
        case "md", "markdown", "mdown", "mkd", "mdx": return .markdown
        case "json", "jsonc", "json5", "jsonl", "ndjson": return .json
        case "yml", "yaml": return .yaml
        case "toml": return .toml
        case "sh", "bash", "zsh", "fish", "shell", "ksh", "env": return .shell
        case "sql", "psql": return .sql
        case "rb", "ruby", "gemspec": return .ruby
        case "php": return .php
        case "dockerfile", "docker": return .dockerfile
        case "mk", "makefile", "make": return .makefile
        case "diff", "patch": return .diff
        default: return .plain
        }
    }
}

public enum PreviewKind: Sendable, Equatable {
    case none
    case markdown
    case html
}

public struct FileInfo: Sendable, Equatable {
    public let url: URL
    public let language: Language
    public let previewKind: PreviewKind

    public init(url: URL) {
        self.url = url
        self.language = Language.detect(url: url)
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "mdown", "mkd", "mdx":
            self.previewKind = .markdown
        case "html", "htm", "xhtml", "svg":
            self.previewKind = .html
        default:
            self.previewKind = .none
        }
    }

    public var supportsPreview: Bool {
        previewKind != .none
    }

    public var defaultWordWrap: Bool {
        language == .markdown || language == .plain
    }

    public static func isProbablyBinary(_ data: Data) -> Bool {
        let sampleCount = min(data.count, 8192)
        guard sampleCount > 0 else { return false }
        var suspicious = 0
        for i in 0..<sampleCount {
            let byte = data[data.startIndex + i]
            if byte == 0 { return true }
            if byte < 7 || (byte > 14 && byte < 32 && byte != 27) {
                suspicious += 1
            }
        }
        return Double(suspicious) / Double(sampleCount) > 0.15
    }
}
