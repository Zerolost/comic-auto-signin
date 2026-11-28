# 50-image QQ batch sender build

Build branch: `build/qqbot-50-batch-20261129`

User flow: configure a public or private GitHub repository, branch and image directory; pair the QQ official bot with the target group; select exactly 50 images; review the confirmation dialog; then tap send. Every selected item produces exactly one QQ group `msg_type: 2` Markdown message. That single message includes the complete filename stem as visible caption and an inline `qqbot-media://image/...` image. It does not send a separate text message.

Before any QQ message POST, all 50 source blobs are downloaded and verified. Sending is serial with a four-second delay. Ambiguous message results are held for user reconciliation and are never retried automatically. Successful per-image records prevent duplicate sends on the next batch run. The app must stay in foreground while a batch is active.

GitHub Actions compiles an unsigned iPhone arm64 IPA with the iOS 26 SDK and runs a mocked integration suite against the production transfer and queue code. The suite intercepts URLSession networking, uses generated PNGs, and does not send to a live QQ group or fetch live repository content.
