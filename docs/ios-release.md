# Ship the iPhone app

## Run locally

Open `ios/ContentManager.xcodeproj`, select the **ContentManager** scheme and choose an iPhone running iOS 17 or later. An XcodeGen spec is checked in at `ios/project.yml` for developers changing target membership. The checked-in project builds directly in Xcode.

Tap **Explore example inbox** on the sign-in screen to open the example inbox. For your own workspace, use the HTTPS origin of your deployed backend and the invited owner's email address. In Supabase's email sign-in template include the numeric OTP variable `{{ .Token }}`.

On a Mac with a bootable simulator, run the UI acceptance test from the Test navigator, or run the following with an available device UDID.

```sh
xcodebuild -project ios/ContentManager.xcodeproj -scheme ContentManager \
  -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
  -resultBundlePath /tmp/ContentManagerUITests.xcresult test
```

Use a clean simulator installation to start the demo test from the sign-in screen. The result bundle includes inbox and draft screenshots. Run the production acceptance check on an actual iPhone with your intended X and LinkedIn accounts installed. Save a fresh draft via ChatGPT, refresh the inbox, compare its source and body, open the composer, cancel, and confirm the draft stays ready. Repeat, post manually, and mark it shared. Try the image via the share sheet, and check what each installed destination accepts. Clipboard fallback is useful for destinations that strip text. Confirm another app also appears in the system sheet.

## TestFlight

1. Enroll the intended owner in the Apple Developer Program, accept the current agreements, register an explicit bundle ID, and create an iOS app record with that same ID in App Store Connect. The local development ID is a placeholder. Choose the seller and bundle ID before uploading.
2. Deploy the backend with real email delivery and verify sign-in from an iPhone. In Xcode Settings → Accounts, sign in to the enrolled Apple Account with permission to upload builds. Use a current Xcode with the SDK Apple accepts. For the April 2026 requirement, use Xcode 26+ with iOS SDK 26+.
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

## App Review and privacy

Give App Review a working review experience. Explain the no-login example inbox in review notes. For account-based functionality, provide an isolated, seeded review deployment and dedicated account with access to the changing OTP throughout review. Apple may require advance approval for use of a fully featured demo mode in lieu of account access. Do not give reviewers the owner's real inbox, email password or production tokens. Keep the backend running while Apple reviews the build.

The app stores its session in the device Keychain and its selected server in app preferences. The authenticated backend holds account email, user ID, profile names and handles, post text, source and image links, uploaded draft images, and status. The included privacy manifest declares linked email address, user ID, photos or videos and other user content for app functionality, plus the app-owned preferences API reason. Review deployment logs, email delivery, third-party image hosting and the actual providers' retention practices when filling in App Store Connect’s privacy label. Publish a real privacy policy for the operating entity with its contact, purposes, service providers, retention and deletion process. The app links to the deployed service’s `/privacy` and `/support` pages. Set `SUPPORT_EMAIL` to a working public contact address. If absent, these pages show `OWNER_EMAIL`. Read both deployed pages and enter their live URLs in App Store Connect.

The account is provisioned outside the mobile app. If a later release adds account creation, implement in-app account deletion as part of that release. Confirm the support link reaches a person who can help with existing workspace access.

[App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) · [App privacy details](https://developer.apple.com/app-store/app-privacy-details/)
