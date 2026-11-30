# Connect the Apple app to your server

Use the **gaia-ios** scheme for iPhone, iPad and the iOS app on Mac. Run uses Debug and Archive uses Release. Both ask for the GAIA website on first launch and use the same discovery and account flows.

For an official device build, put `DEVELOPMENT_TEAM = YOUR_TEAM_ID` in the ignored `Gaia/Configs/Signing.local.xcconfig`, or supply the setting in your signing CI. The checked-in bundle ID is `com.gaiaframework.gaia`.

For an independently signed fork, copy [Fork.example.xcconfig](../Gaia/Configs/Fork.example.xcconfig) to that same local path. Set your own team and bundle ID. Both Debug and Release use the same Info.plist and honor the app’s standard `CODE_SIGN_ENTITLEMENTS` setting. The fork starts with an empty entitlements file. Enable the capabilities your team has provisioned. For an existing installation, preserve its team, bundle ID, and Keychain access groups so an update can still read the saved session.

End users enter their GAIA website in the app. The selected deployment handles provider registration, sign-in, and account linking through the browser. Account Access fetches authenticator availability and enrollment from the signed-in server at `GET /auth/totp/status`.

1. Open **Connect to a server** and enter the HTTPS address used in your browser. Review the **GAIA website** address. If a separate server handles sign-in, check the **Account server** address too. Select **Connect**.
2. Select **Sign in to GAIA**. Complete the selected installation's login in the system browser. GAIA checks the issuer, state and proof key before accepting the session.
3. To link another sign-in method, open **Account Access**. To grant mailbox, drive or calendar access, use the separate Google or Microsoft integration settings. GAIA verifies connected accounts with the server.
4. To select a different installation, open Settings and choose **Change server**. Confirm the sign-out, then connect to the next installation.

## Configure discovery

Enable `ios` in the backend setting `auth.clients.enabledNativeApps`. Serve the deployment’s OAuth metadata at `/.well-known/oauth-authorization-server` on the website origin. If the account server (OAuth issuer) uses a different origin, serve the same settings there too. The app fetches the metadata directly over HTTPS and checks that both origins identify the same installation.

For example, a deployment can use these three addresses:

| Purpose | Example |
| --- | --- |
| Website the user enters | `https://gaia.example.com` |
| Discovery on the separate account server | `https://api.example.com/.well-known/oauth-authorization-server` |
| API address advertised in `gaia_mobile.api_base_url` | `https://api.example.com/api/v1` |

In this example, the website also serves `https://gaia.example.com/.well-known/oauth-authorization-server`. The API must share the issuer’s HTTPS origin and may use the root or a mount path. An explicit port is part of the origin. Use certificates trusted by both the device and the browser.

Configure web identity registrations and provider secrets on the selected GAIA deployment. Register workspace integration callbacks separately from sign-in. Google web sign-in also requires a compatible cookie domain and a registered web origin.

## Browser returns

Debug and Release register `com.gaiaframework.gaia` on iPhone, iPad and Mac. The selected server advertises `gaia_mobile.apple_login: app_scheme_v1` and S256 at both discovery origins. Users enter one website. Each deployment handles its own login, provider consent and token exchange. The operating system routes the final return to the initiating authentication session.

| Operation | App return | Verification |
| --- | --- | --- |
| Sign in | `com.gaiaframework.gaia:/oauth/callback` | Exact path, selected issuer, state and PKCE S256 |
| Account Access | `com.gaiaframework.gaia:/account-access/callback` | Fresh client state, provider result and refreshed account information |

MCP providers return to the selected deployment over HTTPS. GAIA resumes the Apple app through its registered scheme. See [MCP servers on Apple devices](mcp-servers.md) for the provider settings.

## Remote notifications

A self-hosted GAIA backend can send alerts directly to an independently signed iPhone app through Apple Push Notification service (APNs). The operator needs access to an enrolled Apple Developer Program team. An existing organization membership works. A free Xcode Personal Team supports basic device testing but cannot provision Push Notifications. App Store publication and a push relay are optional. [Apple’s iOS capability matrix](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)

### Sign the app

1. In Apple Developer → Certificates, Identifiers & Profiles, register an explicit App ID for your fork’s bundle ID and enable **Push Notifications**.
2. Open `gaia-ios.xcodeproj` and select the **gaia-ios** scheme. Copy the fork signing example as described above. Keep its entitlements setting and enter the team and bundle ID registered in step 1.
3. For the **Gaia** app target, enable **Push Notifications** under **Signing & Capabilities** and use a profile for the same App ID. Automatic signing can manage the profile. The fork example selects `Gaia/Configs/Fork.entitlements`, initially empty. Confirm the capability lands in the entitlement file used by both configurations. Visible reply alerts only require Push Notifications; the Remote notifications background mode is for background processing.
4. Build for a physical iPhone. To verify the signed product, run `codesign -d --entitlements :- "/path/to/Gaia.app"` on the Mac. Check the team, application identifier, and `aps-environment`. A value of `development` uses the APNs sandbox, even for a development-signed Release build. TestFlight and App Store distribution use `production`. [Apple’s APS environment reference](https://developer.apple.com/documentation/bundleresources/entitlements/aps-environment)

### Configure the selected GAIA backend

In your Apple Developer team’s **Keys** section, create or reuse an APNs signing key authorized for the bundle ID and environment above. Record its Key ID and store the downloaded `.p8` file securely. The backend needs the key’s **PEM contents**. Keep it in your server secret store, outside the iOS project and source control. [Apple’s APNs authentication key guide](https://developer.apple.com/help/account/capabilities/communicate-with-apns-using-authentication-tokens/)

| Backend environment variable | Value |
| --- | --- |
| `NOTIFICATIONS_PUSH_APNS_ENABLED` | `true` |
| `NOTIFICATIONS_PUSH_APNS_TEAM_ID` | The Apple team that signed the app and owns the key |
| `NOTIFICATIONS_PUSH_APNS_BUNDLE_ID` | The installed Gaia app target’s bundle ID, e.g. `org.example.gaia` |
| `NOTIFICATIONS_PUSH_APNS_KEY_ID` | Key ID for the APNs signing key |
| `NOTIFICATIONS_PUSH_APNS_PRIVATE_KEY` | Secret PEM contents of the matching `.p8`, including its header, footer and line breaks |
| `NOTIFICATIONS_PUSH_APNS_USE_SANDBOX` | `true` for a signed development entitlement, `false` for production |

Apply the configuration to the running backend and any separately deployed push sender. The server configures one direct APNs team, bundle ID and environment at a time. In the app, connect to your usual GAIA website and sign in. GAIA reads the selected API’s authenticated `GET /notifications/push/config` and checks the advertised identity against the installed app before enrolling it. Switching servers repeats this check. Keep APNs credentials on the backend.

### Verify a reply alert

1. On the iPhone, allow notifications for GAIA. If you previously declined, open iOS **Settings → Notifications → GAIA** and enable **Allow Notifications**.
2. In GAIA **Settings → Push Notifications**, enable **Conversation Responses**. It defaults to off for a new account. System permission and this per-account preference are separate.
3. Send a chat request that takes long enough to finish after you leave the app. Return to the Home Screen or lock the phone while GAIA is working. Close the same conversation on other active GAIA clients for this test. GAIA suppresses a reply notification when it sees you actively reading that conversation.
4. When the reply finishes, check the Lock Screen or Notification Center and tap the alert to open the conversation. If the inbox updated but you saw no banner, check the category toggle, iOS alert settings and Focus. If GAIA shows **Remote Push Unavailable**, inspect the authenticated endpoint’s `apns.enabled`, `teamId`, `bundleId` and `environment` against the signed build. Sign-in and the in-app inbox remain available on servers without matching direct push.
