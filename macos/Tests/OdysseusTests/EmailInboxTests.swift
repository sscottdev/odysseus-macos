import AppKit
import Testing
@testable import Odysseus

@Test func sanitizerStripsActiveContentAndBlocksRemoteImages() {
    let html = """
    <html><head><style>body{background:url(https://t.example/bg.png)}</style></head>
    <body onload="x()"><script>alert(1)</script><iframe src="https://e.x"></iframe>
    <p style="background-image: url('https://t.example/p.gif')">Hi <a href="javascript:steal()">x</a></p>
    <img src="https://t.example/pixel.gif?a=1&amp;b=2" alt="Logo"><img src='cid:abc'>
    <img src="data:image/png;base64,AAAA"><link rel="stylesheet" href="https://e.x/s.css">
    <table background="https://e.x/t.png"><tr><td>cell</td></tr></table></body></html>
    """
    let out = EmailHTML.sanitize(html)
    for banned in ["<script", "<style", "<iframe", "onload", "javascript:", "url(", "<link", "background=", "t.example", "e.x/"] {
        #expect(!out.html.contains(banned), "still contains \(banned)")
    }
    #expect(out.blockedImages == ["https://t.example/pixel.gif?a=1&b=2"])
    #expect(out.html.contains("[Logo]") && out.html.contains("[inline image]"))
    #expect(out.html.contains("data:image/png;base64,AAAA") && out.html.contains("cell"))
}

@Test func sanitizerInlinesFetchedImagesOnly() {
    let html = #"<img src="https://a.x/1.png" width="900" onerror="x()"><img src="https://a.x/2.png">"#
    let out = EmailHTML.sanitize(html, inlined: ["https://a.x/1.png": "data:image/png;base64,QQ=="])
    #expect(out.html.contains(#"<img src="data:image/png;base64,QQ==""#))
    #expect(!out.html.contains("a.x/1.png") && !out.html.contains("onerror"))
    #expect(out.blockedImages == ["https://a.x/2.png"])
}

@Test func folderOrderingMatchesWeb() {
    let sorted = EmailInboxModel.sortedFolders(["Work", "[Gmail]/Trash", "INBOX", "[Gmail]/Sent Mail", "[Gmail]/All Mail", "[Gmail]/Spam"])
    #expect(sorted.priority == ["INBOX", "[Gmail]/Sent Mail", "[Gmail]/All Mail", "[Gmail]/Spam", "[Gmail]/Trash"])
    #expect(sorted.others == ["Work"])
    #expect(EmailInboxModel.displayName("[Gmail]/All Mail") == "Archive / All Mail")
    #expect(EmailInboxModel.displayName("[Gmail]/Sent Mail") == "Sent")
}

@MainActor @Test func renderKeepsTextAndThemesColour() {
    let out = EmailHTML.render(html: "<p><b>Bold</b> and <a href=\"https://x.io\">link</a></p>", plain: nil, fg: .red)
    #expect(out.string.contains("Bold and link"))
    #expect(out.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .red)
    let plain = EmailHTML.render(html: nil, plain: "see https://x.io", fg: .red)
    #expect(plain.attribute(.link, at: 6, effectiveRange: nil) != nil)
}
