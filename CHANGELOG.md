# Changelog

## GAIA Apple 1.16.0

App 1.15 (build 16) and GaiaSDK 0.22.0

- Use **Agent Teams** in chat, assistants and compatible Live calls. Save roles, edit dependencies, review results with media evidence and check when workers retrieve peer messages.
- Open **Inspect conversation → Team turns** to compare worker timelines, review decisions and approval waits. Inspect each attempt’s run and see how requested revisions contribute to usage and cost.
- Pin chats across your devices and search numbered titles when conversations share a name. Pinning leaves Fresh and recall settings unchanged.
- Fixed **Edit → Select Chats → Delete** so it removes the confirmed chats across devices. Filtering clears hidden selections.
- Browse long conversations in pages, jump to the latest reply and open a cited message from chat or voice without losing your draft.
- Separate images into editable layers with compatible Ideogram models in chat or **Media Library**. Move and link layers, compare with the original and export SVG or PNG.
- GaiaSDK adds team management and inspection, conversation pinning, message pages, source references and requests for editable image layers.

## GAIA Apple 1.15.0

App 1.14 (build 15) and GaiaSDK 0.21.0

- Added **Desk** for contacts, mail, follow-ups and documents. Review account-specific changes before sending mail or updating files.
- Added interactive answers to personal text chats on supported servers. They start off. Choose **Settings → Tools → Interactive answers** to enable them for one reply at a time or automatically.
- Added **Inspect run** for model and tool activity, approval waits, child runs, token usage and costs. Compatible servers can also offer feedback and sanitized evaluation exports.

- Added **Inspect conversation** to the chat menu when supported by the server. Browse recent and older turns, check page totals and model costs, and open an individual run.
- Added available instruction, tool, settings, agent and release revisions to **Inspect run**.
- Added Swift SDK support for Desk, interactive answers, inspection and optional coverage counts. Compatible servers can opt into content-free stage counts alongside sampled timing batches. Older servers receive the existing timing format.
