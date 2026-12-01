# Content Manager release status

## 1 December 2026

| Milestone | Verified in this project | Remaining acceptance |
| --- | --- | --- |
| Backend and database | Next.js production build, compiled HTTP routes, three SQL migrations and owner-access checks on isolated PostgreSQL 17.5 | Deploy the exact commit to a dedicated Vercel and Supabase project, then test live sign-in and the private data API. |
| ChatGPT and images | MCP creates a draft, imports real image bytes through a simulated external provider, and returns a stable record on an identical retry. The Swift share model consumes the resulting API response. | Install the private Content Manager connection in the intended ChatGPT workspace and import a generated image from a real conversation. |
| iPhone | The complete Swift sources and UI test bundle compiled and linked in diagnostic builds. The regenerated Xcode project includes the app icon, demo artwork and privacy manifest. | Run the asset-inclusive Release archive and UI tests with an available simulator runtime. Validate the installed X and LinkedIn share extensions on iPhone. |
| Hourly drafts | Scheduler prompt and per-profile, per-hour request IDs are prepared. | Run the first background task under the real account and match its saved draft ID on iPhone. |
| Distribution | Internal-only TestFlight and App Store export profiles are included. | Confirm account ownership, sign the build, upload to App Store Connect, verify the private tester install and subsequently submit the tested app for review. |

The local Xcode session reported no available simulator runtimes and zero valid signing identities. The compiled app-code and test-bundle checks excluded the asset compiler. The full archive and device installation remain pending. The source package includes CI checks that exercise the complete asset-inclusive archive and simulator UI suite when run on GitHub.

## Where this follows MediaManager

Both projects use Next.js on Vercel, Supabase, a private Streamable HTTP MCP connection, SwiftUI on iPhone and an owner-only TestFlight stage. Content Manager's OAuth connection and email sign-in use its own workspace credentials. Its deliverable is a post draft and an optional shareable image. Posting is a user action in the destination app.

The primary source belongs to `karthicksakkaravarti/ContentManager`. The owner has designated a separate Content Manager GitHub, Vercel and Supabase account for the deployed copy.
