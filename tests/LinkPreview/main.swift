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

assert(destinationLabel("https://example.com/?source=liftlink#bookmark") == "example.com/?source=liftlink#bookmark")
assert(destinationLabel("https://example.com/a%20b?tag=one%26two&sort=recent") == "example.com/a%20b?tag=one%26two&sort=recent")
assert(destinationLabel("https://example.com/#section%202") == "example.com/#section%202")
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
assert(truncatedWebLinkPrefix("example.com/long-path…") == "example.com/long-path")
assert(truncatedWebLinkPrefix("https://example.com/long-path...") == "https://example.com/long-path")
assert(truncatedWebLinkPrefix("http://localhost:8080/path…") == "http://localhost:8080/path")
assert(truncatedWebLinkPrefix("http://[::1]/path…") == "http://[::1]/path")
assert(truncatedWebLinkPrefix("example.com/redirect?to=https://other.example/lo…") == "example.com/redirect?to=https://other.example/lo")
for text in ["Wait…", "example.com/complete", "See example.com/long-path…", "file:///tmp/example.com…"] {
    assert(truncatedWebLinkPrefix(text) == nil)
}
let copied = "https://example.com/long-path?tag=one%26two#section..."
assert(copiedWebLink(copied, matching: "example.com/long-path") == copied)
assert(copiedWebLink(copied, matching: "https://example.com/long-path") == copied)
assert(copiedWebLink(copied, matching: "HTTPS://example.com/long-path") == copied)
assert(copiedWebLink(copied, matching: "http://example.com/long-path") == nil)
assert(copiedWebLink(copied, matching: "example.com/unrelated") == nil)
assert(copiedWebLink(copied + "\nhttps://example.org/", matching: "example.com/long-path") == nil)
print("Link preview checks passed.")
