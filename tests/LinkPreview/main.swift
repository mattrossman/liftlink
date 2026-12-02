import Accessibility
import Foundation

func archive(_ values: [String]) throws -> Data {
    let contents = values.map { AXCustomContent(label: "Description", value: $0) }
    return try NSKeyedArchiver.archivedData(withRootObject: contents, requiringSecureCoding: true)
}

let fileTooltip = try archive(["/Users/example/Daily Notes/Draft #2%.md"])
assert(fileLink(fromCustomContent: fileTooltip) == "file:///Users/example/Daily%20Notes/Draft%20%232%25.md")
for description in ["", "/", "//example.com/file", "Open /tmp/draft.md", "draft.md", "/tmp/a\n/tmp/b"] {
    let tooltip = try archive([description])
    assert(fileLink(fromCustomContent: tooltip) == nil)
}
let ambiguousTooltip = try archive(["/tmp/a", "/tmp/b"])
assert(fileLink(fromCustomContent: ambiguousTooltip) == nil)

assert(destinationLabel("https://example.com/a/b?token=secret#section") == "example.com/a/b")
assert(destinationLabel("http://localhost:8080/a%20b") == "localhost:8080/a%20b")
assert(destinationLabel("http://[::1]:8080/path") == "[::1]:8080/path")
assert(destinationLabel("https://user:password@example.com/") == "example.com/")
assert(destinationLabel("mailto:person@example.com") == "mailto link")
assert(destinationLabel("file:///private/Daily%20Notes/Draft%20%232%25.md") == "/private/Daily Notes/Draft #2%.md")
assert(destinationLabel("not a link") == "Link")
assert(standaloneLink("https://github.com/supabase/mcp/pull/508") == "https://github.com/supabase/mcp/pull/508")
assert(standaloneLink("HTTPS://example.com") != nil)
for text in ["", "lib.rs", "README.md", "example.com", "me@example.com", "Review https://example.com", "https://example.com then https://example.org", "👀 https://example.com"] {
    assert(standaloneLink(text) == nil)
}
print("Link preview checks passed.")
