# Changelog

## Unreleased

## GAIA Apple 1.19.0

App 1.18 (build 19) and GaiaSDK 0.25.0

- Approve, verify or remove trusted GAIA Code devices from Assistant.
- Review saved changes after an interrupted check, retry eligible verification without replaying the task, or continue with new instructions.
- Keep acknowledged failures in Recent. Archive and search now use the same loaded sessions as the filter counts.

## GAIA Apple 1.17.0

App 1.16 (build 17) and GaiaSDK 0.23.0

- Save reusable Agent Teams with task dependencies, evidence requirements and a choice of scheduling strategies on compatible servers.
- Inspect worker attempts, threaded messages and shared deliverables. Review the evidence attached to a specific result before accepting it.
- Configure resource access, fallback models and reuse of accepted findings in a project. Choose a team in the destination project when importing workflows and pin its revision.
- GaiaSDK adds team templates, workspace and review models, scoped team selection and workflow bindings. Existing calls that omit the template still work.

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
