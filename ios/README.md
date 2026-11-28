# QQBotConsole 2.0

Native iOS 26 app for manually sending exactly 50 images from a configured GitHub repository to one QQ group.

Each image produces one QQ Markdown (`msg_type=2`) message. The visible caption is the filename without its final extension; that same Markdown message embeds the corresponding `qqbot-media://image/...` reference. Images are read from a public repository anonymously or a private repository using a read-only GitHub fine-grained token stored in Keychain. QQ AppSecret and the paired group identifier are stored in Keychain; group identifiers and tokens are redacted from logs.

Before sending, the app verifies all 50 GitHub blobs, image types, sizes, and checksums. The user must confirm the batch. Sends are serialized with a four-second delay; a message with an ambiguous network result is never automatically retried. A local per-image delivery ledger prevents confirmed duplicates. The app stays foreground-active during a send; do not leave the app while a batch runs.

GitHub Actions uses Xcode 26 on macOS to create an unsigned arm64 IPA and run a mocked offline integration suite. The tests intercept every HTTP/HTTPS request and never contact QQ or GitHub.
