# GAIA Apple documentation

If you just cloned the repository, start with [Run the app](../README.md#run-the-app). For help with a specific feature, choose a guide below.

| I want to… | Guide |
| --- | --- |
| Connect my iPhone, iPad, or Mac to my GAIA deployment, sign in, or switch servers | [Connect the Apple app to your server](self-hosted-server.md) |
| Try animated voice, chat and background reactions on iPhone, iPad or Apple silicon Mac | [AI Companion and Mac acceptance checklist](ai-companion.md) |
| Give my signed build remote reply alerts and verify delivery on a device | [Configure and test direct APNs](self-hosted-server.md#remote-notifications) |
| Use the API from my own Swift app or package | [GaiaSDK usage, API coverage, and versioning](swift-sdk.md) |
| Connect an MCP provider or review a tool request in chat | [MCP servers on Apple devices](mcp-servers.md) |
| Enroll a device, configure its rules, or view a live camera | [Connected devices and live media](connected-devices.md#native-workflows) |
| Work with voice sessions, dictation, transcription, or speech output | [Live voice](live-voice.md) · [Speech](speech.md) |
| Pin a chat, open a source or test long transcripts | [Conversation history](swift-sdk.md#pinning-chats-and-reading-earlier-messages) |
| Understand the progress shown in a conversation | [Chat Runs, recovery, and tool approvals](tool-status.md) |
| Work on projects, scheduled tasks, or remote desktops | [Projects, tasks, and Computers](workspace.md) |
| Design workflows, manage triggers, or inspect executions | [Workflows](workflows.md) |
| Set working hours and time zones, review forecasts and evidence, or control proactive alerts | [Insights](swift-sdk.md#proactive-intelligence) |
| Keep work updates quiet, find a step that fits, compare forecasts, or review routine advice | [Contextual planning](contextual-planning.md) |
| Build and test changes locally | [Developer test commands](../README.md#test-your-changes) |

### Paint an area for an image edit

Choose **Use for edit** on a saved Library image or a generated image in chat. Enable **Image Editing** for the chat or assistant and choose a tool-capable chat model. When the server advertises an editor with painted-mask support, the first saved image offers **Select area**. Additional images are references.

Paint over the area to change. Pinch or open **Zoom** to work on details. Drag with two fingers to pan, or choose **Move** on iPad and Mac to pan with a finger or pointer. Use **Erase**, **Undo**, or **Redo** to refine the mask. **View original** temporarily hides it.

Choose **Use selection**, select an image editor, describe the change, and send. Review the tool approval if prompted. GPT Image can also change details outside your selection. Open the sent image to compare the painted area with the original. For a whole-image edit, send the saved reference without a selection.
