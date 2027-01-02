# GAIA for iOS

[![CI](https://github.com/gaia-framework/gaia-ios/actions/workflows/objective-c-xcode.yml/badge.svg?branch=main)](https://github.com/gaia-framework/gaia-ios/actions/workflows/objective-c-xcode.yml) [![SonarQube Cloud Quality Gate](https://sonarcloud.io/api/project_badges/measure?project=gaia-framework_gaia-ios&metric=alert_status)](https://sonarcloud.io/dashboard?id=gaia-framework_gaia-ios)

GAIA is a SwiftUI client for your own GAIA server. Use it on iPhone, iPad, or an Apple silicon Mac running the iPad app. You can chat with an assistant, review tool approvals, make voice calls, organize conversations into projects, and use tasks and remote Computers. The features and providers available to you depend on the server you connect to.

This repository contains the Apple app and **GaiaSDK**, the Swift package the app uses to talk to GAIA. To sign in, you need a running GAIA Framework deployment with a website, an API, and an account on that deployment. You can build the app and run the default tests before you have a server.

Open **Settings → AI Companion** to preview GAIA's optional character and choose where it appears. The [companion guide](docs/ai-companion.md) describes voice, chat, background work, privacy and local Apple testing.

When your server offers music generation, open **Media Library → Create music**. The app discovers music models through the authenticated `GET /api/v1/music/models` endpoint. You can start with a prompt, upload an instrumental, or edit a saved song. See [Creating music](docs/swift-sdk.md#creating-music) for the chat and Swift SDK workflows.

## Coding tasks from personal chat

Open **More → Code** to start a task, open a shared session or review recent work. The **Workspace** section groups available routines, GitHub repositories and device pairing. **Paired devices** lets you compare a trusted sign-in request, verify a device again or remove its access. See [the SDK guide](docs/swift-sdk.md#optional-trusted-code-devices). **Needs attention** filters loaded sessions to pending decisions, blocks and failures.

Open a failed session to inspect saved changes. **Retry check** runs only an eligible verification step after confirmation. **Continue** focuses the follow-up field for a new turn. **Acknowledge failure** clears just this alert and keeps the session in Recent. Use **Undo acknowledgment** to bring the alert back. **Archive** moves an inactive session out of Recent and the filter counts. Clear the filter and expand **Archived** to restore it. Counts cover loaded sessions matching your search. A new failure, question or approval can require attention again.

In a saved personal chat, tap **New coding task** above the composer. Choose one repository, check the model and instructions, then tap **Start**. The card tracks progress while you chat. Tap it to see the diff and checks, answer questions, stop a running task or request changes. Reopening the conversation restores its tasks. Use the sliders beside the card or **Conversation options → Coding tasks** to switch tasks, open Code or manage the existing Assistant GitHub connection.

In a session, use the follow-up field below the review to request another change. Expand the editor to write a longer prompt, then tap **Done** to keep editing inline. When available, choose a model and reasoning effort before sending. While a task runs, you can queue one follow-up. Stopping the current task also cancels its queued follow-up.

In a new personal chat, tap **Use GAIA Code in this chat** before your first message. When the server offers them, two controls apply while this chat is open. **Suggest tasks for review** lets GAIA draft a request that you review before starting. **Manage tasks from chat** separately allows GAIA to list repositories, start work, check progress, retrieve results, continue or stop tasks on request. Both start off. The panel shows whether you have to confirm each change. A policy change turns management off until you enable it again. Projects and custom Assistants do not inherit these tools.

For a simulator check, run `python3 scripts/continuity-fixture.py --chat-code` and pass its loopback port to the test runner as `GAIA_CHAT_CODE_UI_PORT`. Run `GaiaUITests.testChatCodeHandoff` once per fixture. The in-memory fixture accepts one reviewed request, simulates a completed diff and checks restoration after relaunch. `GaiaUITests.testCodeOverview` checks the full-screen list, action sizes and filters.

Run `python3 scripts/continuity-fixture.py --follow-up` for a separate reviewed task. Pass the port as `GAIA_CODE_FOLLOW_UP_UI_PORT` and run `GaiaUITests.testCodeFollowUp` once per fixture. It checks the test output, draft retention, model selection, follow-up request, queue and stop confirmation.

## Agent Teams

On a server with Agent Teams enabled, open **Chat settings → Delegation → Agent Teams**. Let the lead choose specialists or use **Create team** to save roles with individual Assistants. Choose **Save and use** to select the new team. Assistant settings and compatible Live calls offer the same choice. The lead can answer simple requests directly.

Open **Create → Agent Teams** to manage reusable teams without changing your chat. On a server that supports coordination, name each role, choose its Assistant, then add tasks with prerequisites and acceptance criteria. Limit model calls per task, reserve resource keys, and request an exact result or a structured result with named fields. Select a project to limit availability. Leave the plan empty to let the lead create tasks for each request.

Servers with coordination version 2 offer three additional options.

- Select a project, then enable **Reuse project knowledge** to carry accepted findings and linked artifact text from successful runs into later work by the same team in that project. Changing projects turns this off. **Workspace → Project knowledge** shows the source task and earlier run for each finding.
- Under **Requirements**, list resource keys under **Shared resources (read only)** when workers can read together. Choose **Exclusive resources** to reserve a key for one worker. The server coordinates reservations across runs.
- Open **Fallback models** on a role to choose up to three tool-capable models. Use the menu beside a model to reorder or remove it. **Hybrid** and **Automatic** can switch providers after a temporary failure before a worker acts. Check data sharing and costs before choosing another provider. Inspect the task’s attempts for the model and reason.

Choose how tasks start and who reviews them under **Execution**.

- **Lead managed** lets the lead assign and review each task.
- **Hybrid** schedules ready tasks and leaves review to the lead.
- **Automatic** can accept an exact result when no additional evidence is required. Other work still needs review.
- **Human supervised** waits for you to assign and review tasks in the plan.

For a Workflow, open an agent step and expand **Agent team**. Choose the revision you want to run. Review and update that step before publishing again if the team changes. When importing a template, choose the project first. Select a saved team once to pin its revision. Changing projects clears the selection.

Open **Agent Team** in a reply or **View plans and workers** in chat settings.

- In **Plan**, choose **Add task** or **Task actions → Edit task and dependencies**. Select every prerequisite that must be accepted first. A new role starts a fresh worker. An existing role can reuse its worker.
- Tap **Awaiting review** or **Blocked** to filter the plan. Expand a task to see its actions. Filter **Tasks** by status or open **Dependencies** to follow a prerequisite or see which work it unlocks. Tap a task to inspect requirements, results and attempts. When available, **Inspect run** opens worker usage and timing.
- In **Workspace**, search the files published by workers. Check the authoring task, compare versions, or open attachments in the Media Library. Attach required artifacts from the current attempt to findings before accepting the task.
- In **Agents**, choose a worker to see its conversation and assignments. Open a specific attempt from Plan to inspect that run, review tool approvals or stop current work.
- Choose **Review result** to accept work, request changes, block or abandon it. You can attach findings and media to an accepted result. When assigning a dependent task, choose the specific findings to share.
- In **Activity**, search thread text and participants, then check decisions and peer message retrieval. When the server supports messaging, enable **Allow peer messages** on each of two tasks before assigning them. The workers can send notes while both tasks are active. Filter threads by type, requests and blockers, or missing acknowledgments. Broadcasts show a separate receipt for each recipient. Open long messages with **Read full message**. A note never grants approval.

See [Agent Teams in the Swift SDK](docs/swift-sdk.md#agent-teams) for the client contract.

## Inspect a conversation or a run

On a compatible server, open **Conversation options → Inspect conversation** in a saved chat. The summary covers the current page of turns, including child runs. Select a turn to see its timeline, approval wait, model and tool activity, versions, token usage and costs. Use **Older** and **Newer** to change pages.

You can also tap the chart next to a run status or choose **More → Inspect run** on an assistant reply. From there, open child runs, rate a finished response when enabled, or export a sanitized evaluation sample. See [Run inspection and client measurements](docs/swift-sdk.md#run-inspection-and-client-measurements) for availability and privacy details.

For a team run, open **Agent teams → Team turns** in **Inspect conversation** and select a turn. In **Inspect run**, expand **Worker timeline** to compare overlapping attempts or open **Team tasks** to review prerequisites, waits and decisions. Select **Inspect attempt** to see the exact worker run. **Usage by worker** separates revision costs. **Peer messages** shows when a worker retrieved a note. It cannot tell you whether the worker used it.

## Interactive answers

On a server that offers interactive answers, choose **Settings → Tools → Interactive answers**. The initial setting is **Off**. Use **On request** to turn on **Interactive** in the composer for one reply, or **Automatic** to let a tool-capable model decide. The setting is specific to your account and server. Voice calls and assistants do not inherit it. You can still use saved answers when the setting is off.

Try “Make an interactive weekend planner with a slider for library hours, a total in minutes, and a checklist.” Change the hours to update the total locally. **Text view** shows the underlying answer. Some models may respond with ordinary chat instead. A tool call can add an extra model turn.

In a saved chat, sliders, checkboxes, checklist progress and option choices can sync across devices. Text fields, dates, filters, chart selections and quiz answers stay in the current view. Changes are never silently sent to the model. Review a suggested follow-up before adding it to an empty draft. You still control when to send it.

The iPhone, iPad and Apple silicon **Designed for iPad** app share the same SwiftUI renderer. See [the SDK guide](docs/swift-sdk.md#interactive-answers) for server configuration, state handling and simulator tests.

## iPhone demo

<a href="docs/iphone-demo.md">
  <img src="docs/media/iphone-demo-cover.jpg" width="560" alt="GAIA on iPhone showing the plan for a five-minute demo"><br>
  Watch the walkthrough (1:08)
</a>

## Run the app

1. On a Mac, install Xcode and an iOS Simulator runtime. The app targets iOS and iPadOS **18.6 or later**. The [build workflow](.github/workflows/objective-c-xcode.yml) records the Xcode version used in CI.
2. Clone this repository and open the project from its root.

   ```sh
   open gaia-ios.xcodeproj
   ```
3. Select the **gaia-ios** scheme and an iPhone or iPad simulator. Let Xcode resolve the Swift packages, then choose **Product → Run**. On an Apple silicon Mac, you can also choose **My Mac (Designed for iPad)** when Xcode offers it.
4. In GAIA, select **Connect to a server** and enter the HTTPS website you use in your browser, such as `https://gaia.example.com`. Review the discovered addresses, tap **Connect**, then **Sign in to GAIA**. The system browser returns you to the app after sign-in.

## Deployment Configuration

| What you want to do | What to configure |
| --- | --- |
| Connect or switch servers | Enter the GAIA **website** in the app. If a different host handles authentication, the review screen also shows the **account server**. To switch later, choose **Change server** in Settings and sign in to the new installation. The same build works with both servers. |
| Enable the Apple app on your server | Include `ios` in `auth.clients.enabledNativeApps`. The website and API must serve matching discovery metadata and use HTTPS trusted by the device. The API can be mounted at the root or under a path such as `/api/v1`. |
| Run an independently signed build on a device | Copy [Fork.example.xcconfig](Gaia/Configs/Fork.example.xcconfig) to `Gaia/Configs/Signing.local.xcconfig`. Set your Apple development team and a bundle ID you own. Xcode uses these private settings for both Debug and Release. |
| Link accounts | Open **Account Access** to add a sign-in method. To give GAIA access to mail, calendars, or files, use **Integrations**. The server operator configures Google, Microsoft, and Apple registrations. Users do not need provider client IDs in Xcode. |
| Receive remote push alerts | Enable Push Notifications for your signed app and configure matching APNs credentials on the selected backend. The in-app inbox also works on deployments without matching push credentials. Follow the [direct push setup and device test](docs/self-hosted-server.md#remote-notifications). |

The [self-hosted setup guide](docs/self-hosted-server.md) covers discovery, signing, browser callbacks, and server switching. If GAIA says the Apple connection feature needs to be enabled, check the [discovery endpoint on the website and account server](docs/self-hosted-server.md#configure-discovery). If this is your first device build, the fork signing example starts with an empty entitlements file so you can enable the capabilities provisioned for your team.

## Use GaiaSDK in another app

In Xcode, choose **File → Add Package Dependencies → Add Local** and select the repository root. Add the **GaiaSDK** product to your target, then `import GaiaSDK`. The package supports iOS 18.6+ and macOS 14+. For a versioned dependency, use the Git URL of the repository that publishes the plain SDK version tags. The [SDK guide](docs/swift-sdk.md) includes a first request, authentication, API coverage, and the distinction between SDK, app, and release versions.

## Test your changes

Run these commands from the repository root on macOS with Xcode selected. The app validation script selects an installed compatible iPhone simulator, builds Debug and Release, runs the default app tests, and analyzes the Debug build.

```sh
swift test
python3 scripts/test-sdk-operation-scope.py
bash scripts/test-swift-sdk-consumer.sh
bash scripts/validate-connected-devices-macos.sh
```

**Live tests are opt-in.** For Runs, Projects, and Tasks, sign in on a disposable QA deployment and set `GAIA_LIVE_TEST_API_URL` in the Xcode test environment to the exact discovered HTTPS **API** address, including its port and path. Enable the relevant suite flag, such as `GAIA_PROJECTS_LIVE=1` or `GAIA_TASKS_LIVE=1`. These suites can create and delete QA data. They skip when the flag or matching server selection is missing. For device-specific setup, see [browser returns](docs/self-hosted-server.md#browser-returns) and [how to verify a reply alert](docs/self-hosted-server.md#verify-a-reply-alert).

## Contributing

See the [contributor guide](CONTRIBUTING.md) for pull requests, version changes, and the release process.

## Documentation

Start with the [documentation index](docs/README.md) for setup, the Swift SDK, MCP connections, connected devices, voice, and chat tools.

## Branding

You’re welcome to keep the GAIA name, logo, and app icon when building for personal use, self-hosting, or contributing to this project. If you distribute your own app publicly, please use a distinct app name and icon unless you have permission from the GAIA maintainers. You’re welcome to describe your app as “based on GAIA” or “compatible with GAIA” where accurate.

## License

GAIA for iOS and GaiaSDK use the [MIT License](LICENSE). The bundled VP8 decoder includes its own [third-party notices](Vendor/DesktopVP8/DesktopVP8Notices.txt).
