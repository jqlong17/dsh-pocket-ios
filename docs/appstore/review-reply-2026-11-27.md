# 回复 App Review（2026-11-27 拒绝，5.1.1(i) / 5.1.2(i)）

> 用途：直接贴到 App Store Connect → 该提交 → Reply to App Review。
> 语言建议：英文正文 + 中文附一段（审核员可能用英文，双语更稳）。

---

Hello, and thank you for the detailed review.

We want to clarify the architecture of DSH Pocket, because it differs from a typical AI app:

**1. The app contains no AI service and no account system.**
DSH Pocket is a client for DeepSeek Harness (DSH), an open-source agent **the user runs on their own computer**. The app connects only to the host the user explicitly pairs by scanning a QR code generated on that computer (over the local network or a tunnel the user creates). We operate no server and never receive user content.

**2. Where data goes.**
Message text, images the user picks, and session context are sent **only to the user's own DSH host**. That host may be configured (by the user) with a model provider such as DeepSeek. Which provider is used — and whether any is used — is decided by the user in their own DSH installation. The app cannot change it.

**3. Changes in the next build (1.1.3 build 31).**
- New in-app consent screen at first launch: it explains **what data is sent, to whom, and for what purpose**, and requires explicit agreement ("Agree and continue" / "Not now") **before any content can be sent**. Consent can be withdrawn at any time in Settings → Data & Privacy.
- Updated privacy policy at https://dsh-pocket-ios.pages.dev/privacy covering what is collected (and what is not), how it is collected, all uses, the third-party model provider relationship, retention (none on our side), and contact details.
- Demo mode is fully local: “Demo mode uses sample data. It never connects or sends any content.” This lets reviewers evaluate the UI without any external service.

**4. App Privacy declaration ("No, we do not collect data").
This matches Apple's definition of "collect" (developer or developer's third-party partners
retaining access). We run no server, the app embeds no analytics/advertising/third-party SDK,
and content is sent only to the DSH host the user runs and controls. A model provider, if any,
is configured by the user on their own machine — not a partner of ours and not in the app.

5. What the app does NOT do.**
No advertising, no tracking (no IDFA), no analytics SDK, no data sale. No contacts, location, or full photo library access; camera is used only to scan a pairing QR code; photo library access only for images the user chooses to send.

Please let us know if you would like any additional clarification. We are happy to provide a video walkthrough of the consent screen and of the connection flow.

Thank you,
Ruska (jiaqi long)

---

中文附注（可一并粘贴）：

你好，感谢审核。DSH Pocket 不是内置 AI 服务的应用：它只是**你自己电脑上运行的 DeepSeek Harness** 的客户端，用户扫码配对后连接到自己那台主机，我们（开发者）不运营服务器、不接收也不保存用户内容。内容最终由用户在自己 DSH 里配置的模型提供方处理。

新版本已加入**首次启动的显式授权页**（说明发送哪些数据、发给谁、用途，并需用户点「同意并继续」；可在「设置 → 数据与隐私」随时撤回），并更新了隐私政策链接。演示模式完全本地、不发送任何内容，便于审核体验界面。

如需我们录制一段授权页与连接流程的视频，请告知。
