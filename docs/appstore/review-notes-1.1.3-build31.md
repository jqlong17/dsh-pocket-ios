## What this build (1.1.3) changes
- Adds an explicit in-app consent screen before any content is sent (what data, to whom, why; withdrawable).
- Adds per-address delete with 3s undo, a fixed-domain (named Cloudflare tunnel) option, clearer diagnostics.
- Fixes: two DSH instances on one computer no longer merge; tables can be selected and copied.

## Product positioning
DSH Pocket is a client for DeepSeek Harness (DSH), an open-source AI agent the user runs on their own computer. No account system, no server of ours: the app connects only to the host the user pairs by QR code, over the local network or a tunnel the user creates. We never receive user content. If the user's DSH is configured with a model provider (e.g. DeepSeek), that is chosen by the user on their own machine.

## How reviewers can test everything without a computer
1. Launch the app → the Data & Privacy consent screen appears. Tap "Agree and continue".
2. On the connect screen tap "Try demo mode". Demo mode uses built-in sample data; it never connects to a network and never sends any content.
3. Demo mode shows the full UI: session list, conversation (Markdown tables, code blocks, images), settings sheet (hosts, connection modes, Data & Privacy).

A real connection is optional and requires the user's own computer with the DSH Pocket plugin; instructions are in the app and at https://dsh-pocket.docs.notta.uk/

## App Privacy declaration ("No, we do not collect data")
Matches Apple's definition of "collect" (developer or developer's third-party partners retaining access): we run no server; the app embeds no analytics/advertising/third-party SDK; content goes only to the DSH host the user runs. A model provider is configured by the user on their own machine — not a partner of ours and not in the app. No tracking, no IDFA.

## Consent screen (new)
Four sections: what data is sent / to whom / AI processing afterwards / what we store, plus "Agree and continue" and "Not now" (nothing can be sent until agreed). Withdraw in Settings → Data & Privacy. Policy: https://dsh-pocket.docs.notta.uk/privacy

## Permissions
Camera: only to scan the pairing QR code (never leaves device). Photo picker: only images the user attaches (sent to their own host). Add-only photo access: saving images to their library. Local network/notifications: reach their host.

## Trademark
"DeepSeek Harness"/"DeepSeek" describe the open-source software the app connects to; this is an independent client, not affiliated with DeepSeek.
