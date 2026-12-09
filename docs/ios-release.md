# Ship the iPhone app

## Run locally

Open `ios/ContentManager.xcodeproj`, select the **ContentManager** scheme and choose an iPhone running iOS 17 or later. An XcodeGen spec is checked in at `ios/project.yml` for developers changing target membership. The checked-in project builds directly in Xcode.

Tap **Explore example profiles**, then open a profile to see its posts. For your own profiles, paste the application API key once and tap **Connect**. The signed build supplies the production HTTPS address.

On a Mac with a bootable simulator, run the UI acceptance test from the Test navigator, or run the following with an available device UDID.

```sh
xcodebuild -project ios/ContentManager.xcodeproj -scheme ContentManager \
  -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
  -resultBundlePath /tmp/ContentManagerUITests.xcresult test
```

Use a clean simulator installation to start the demo test from the connection screen. The result bundle includes profile and draft screenshots. Run the production acceptance check on an actual iPhone with your intended X and LinkedIn accounts installed. Save a fresh draft with an image to an X profile via ChatGPT and compare the source and body in Content Manager. Tap **Save image & open X**, allow adding to Photos, and check that the draft text is prefilled and the image is available from X’s photo picker. Cancel in X and return to the draft. Check that the image stays visible, the draft remains ready and reopening X from the same detail does not save another copy. After a real post, mark it shared. Repeat from **Share draft with image** and verify that the destination receives the attachment.

## TestFlight

1. Enroll the intended owner in the Apple Developer Program, accept the current agreements, register an explicit bundle ID, and create an iOS app record with that same ID in App Store Connect. The local development ID is a placeholder. Choose the seller and bundle ID before uploading.
2. Deploy the backend and verify the app key from an iPhone. In Xcode Settings → Accounts, sign in to the enrolled Apple Account with permission to upload builds. Use a current Xcode with the SDK Apple accepts. For the April 2026 requirement, use Xcode 26+ with iOS SDK 26+.
3. Set the following values in the environment and run `scripts/archive-ios.sh`. Use a new build number for each upload within the same version. The script creates a signed Release archive and lets Xcode manage provisioning.

   | Setting | Value |
   | --- | --- |
   | `CM_TEAM_ID` | Apple Developer team ID |
   | `CM_BUNDLE_ID` | Registered explicit iOS app identifier |
   | `CM_BUILD_NUMBER` | Positive integer for this build |
   | `CM_SERVER_URL` | Public HTTPS origin of the live Content Manager service |
   | `CM_ARCHIVE_PATH` | Optional output path ending in `.xcarchive` |

4. Open the archive in Xcode Organizer, select **Distribute App → App Store Connect** and upload. Wait for processing and answer the export-compliance questions for the actual release. Add the processed build and your App Store Connect user to an internal TestFlight group. Open the TestFlight invitation on your iPhone and install. For external testers, complete Test Information and submit the first build to TestFlight App Review as required.
5. A public App Store release is separate. Complete product metadata, support and privacy URLs, app privacy answers, age rating, distribution and review information in App Store Connect. Upload genuine iPhone screenshots, select the tested build and submit for review when ready.

[Apple SDK minimums](https://developer.apple.com/news/upcoming-requirements/) · [Upload and distribution](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-workflow/) · [Internal testers](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/) · [External testers](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/)

### Export an IPA

For an owner-only beta matching the MediaManager workflow, export the signed archive to an internal-only IPA. The export profile uses the team that signed the archive. Upload the resulting IPA through Transporter to the **Content Manager** app record and assign it to its internal owner testing group. Paste the contents of `ios/release/WhatToTest.txt` into the build’s **What to Test** field. An internal-only build can only be used for internal TestFlight testing. For public distribution, build with a new number and select the `app-store` export option. Both options produce a local IPA.

```sh
scripts/export-ios.sh internal-testflight "$CM_ARCHIVE_PATH"
# When preparing a subsequent public release
scripts/export-ios.sh app-store "$CM_ARCHIVE_PATH"
```

Set `CM_ARCHIVE_PATH` to the signed archive printed by the archive script before running the export.

### Ready draft notifications

Enable Push Notifications on the registered Apple app identifier and use a production APNs signing key scoped to that identifier. Set `APNS_TEAM_ID`, `APNS_KEY_ID`, `APNS_TOPIC` (the app bundle identifier), and `APNS_PRIVATE_KEY` in the production backend. Store the PEM contents of the `.p8` key as a sensitive server variable. Apply the push-device migration before deploying the backend. [Apple push setup](https://developer.apple.com/documentation/usernotifications/registering-your-app-with-apns) · [Topic-specific keys](https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns)

On a TestFlight iPhone, connect to the hosted workspace and choose **Turn on Ready draft alerts** in the connection menu. After accepting the iOS permission prompt, send the app to the background and save one test draft with a fresh request ID. Check that the alert shows the profile name and draft title and opens the matching draft. Retry with the same request ID and check that a single alert arrived. Turn the setting off and save a second test draft to verify opt-out.

## App Review and privacy

Give App Review a working review experience. Explain the no-login example profiles in review notes. For functionality that needs the backend, provide an isolated, seeded review deployment and a dedicated review app key. Apple may require advance approval for use of a fully featured demo mode in lieu of account access. Use seeded content and dedicated review credentials. Keep the backend running while Apple reviews the build.

The app stores its private connection in the device Keychain. The authenticated backend holds account email, user ID, profile names and handles, post text, source and image links, uploaded draft images, and status. The iPhone connection form sends the app key. The owner email is set by the administrator on the server. The iPhone privacy manifest declares linked user ID, photos or videos and other user content for app functionality, plus the app-owned preferences API reason. Review deployment logs, third-party image hosting and the actual providers' retention practices when filling in App Store Connect’s privacy label. Publish a real privacy policy for the operating entity with its contact, purposes, service providers, retention and deletion process. The app links to the deployed service’s `/privacy` and `/support` pages. Set `SUPPORT_EMAIL` to a working public contact address. Read both deployed pages and enter their live URLs in App Store Connect.

The account is provisioned outside the mobile app. If a later release adds account creation, implement in-app account deletion as part of that release. Confirm the support link reaches a person who can help with app access.

[App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) · [App privacy details](https://developer.apple.com/app-store/app-privacy-details/)
