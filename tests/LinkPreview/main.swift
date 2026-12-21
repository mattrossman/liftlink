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
assert(TruncatedWebLink("http://localhost:8080/path…") != nil)
assert(TruncatedWebLink("http://[::1]/path…") != nil)
assert(TruncatedWebLink("example.com/redirect?to=https://other.example/lo…") != nil)
for text in ["Wait…", "example.com/complete", "See example.com/long-path…", "file:///tmp/example.com…", "https://example.com/a...b"] {
    assert(TruncatedWebLink(text) == nil)
}
let copied = "https://example.com/long-path?tag=one%26two#section..."
for label in ["example.com/long-path…", "https://example.com/long-path...", "HTTPS://example.com/long-path…"] {
    assert(TruncatedWebLink(label)?.destination(from: copied) == copied)
}
for label in ["http://example.com/long-path…", "example.com/unrelated…"] {
    let preview = TruncatedWebLink(label)
    assert(preview != nil && preview?.destination(from: copied) == nil)
}
assert(TruncatedWebLink("example.com/long-path…")?.destination(from: copied + "\nhttps://example.org/") == nil)

let initiative = "https://example.com/initiative/liftlink-test/overview"
for label in ["example.com/initiative/…/overview", "example.com/initiative/.../overview"] {
    let preview = TruncatedWebLink(label)
    assert(preview?.destination(from: initiative) == initiative)
    assert(preview?.destination(from: "https://example.com/initiative/liftlink-test/settings") == nil)
    assert(preview?.destination(from: "https://example.org/initiative/liftlink-test/overview") == nil)
}
print("Link preview checks passed.")
