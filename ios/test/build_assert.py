from pathlib import Path
import re
root = Path('ios/ConsoleKit')
client = root / 'GitHubClient.swift'
checks = {
  'exact batch of 50': '选下 50 张' in (root / 'LibraryView.swift').read_text() and 'images.count == 50' in (root / 'SendController.swift').read_text(),
  'one Markdown image message per image': 'MarkdownMessage(msgType: 2' in (root / 'QQClient.swift').read_text() and 'imageMessage(stem:' in (root / 'SendController.swift').read_text(),
  'same message includes filename and media reference': 'static func imageMessage(stem: String, mediaReference: String) -> String' in (root / 'Models.swift').read_text() and 'return "**" + label + "**\\n\\n![" + label + "](" + mediaReference + ")"' in (root / 'Models.swift').read_text(),
  'manual confirmation before start': 'Button("确认发送") { start() }' in (root / 'LibraryView.swift').read_text(),
  '4-second pacing': '4_000_000_000' in (root / 'SendController.swift').read_text(),
  'ambiguous messages blocked': 'case .ambiguousMessage' in (root / 'SendController.swift').read_text(),
  'media limit refuses without deleting existing files': 'requireMediaCapacity' in (root / 'SendController.swift').read_text() and 'deleteMedia(' not in (root / 'SendController.swift').read_text(),
  'public repository no token permitted': 'raw.githubusercontent.com' in client.read_text() and 'token.isEmpty' in client.read_text(),
  'private repo PAT available': 'Authorization' in client.read_text(),
  'no raw OpenID entry field': 'groupOpenID = $groupOpenID' not in (root / 'SettingsView.swift').read_text(),
}
for name, ok in checks.items(): print(('PASS' if ok else 'FAIL') + ' ' + name)
raise SystemExit(0 if all(checks.values()) else 1)
