# Content Manager

A private iPhone draft inbox. Ask ChatGPT for content, review it on your phone, then finish posting in X, LinkedIn or another installed app. Each draft belongs to a named social profile and can carry a source and one image.

## Release plan

| Milestone | Acceptance check |
| --- | --- |
| Private workspace | Sign in with the invited email and see only this owner's profiles and drafts. |
| ChatGPT authoring | Create a profile, import an optional image and save a draft over the hosted MCP connection. A retry for the same slot returns the original draft. |
| iPhone sharing | See the same draft on iPhone. Open the X composer or the system share sheet. Cancelling leaves it Ready. After posting, explicitly mark it Shared. |
| Hourly generation | The intended ChatGPT workspace completes one scheduled, sourced draft unattended. Verify the ID on iPhone. |
| TestFlight and App Store | Upload a signed build to the intended Apple team, install it on a physical iPhone via TestFlight, check external apps, then submit the tested build for App Review. |

Content Manager uses the same Next.js, Vercel, Supabase, remote MCP and SwiftUI stack as MediaManager. Each project has its own repository, deployment, database, connection and iOS app record. The scheduler runs in ChatGPT, so it can create drafts while the iPhone is offline. Apple and each receiving app control the available share extensions, the items they accept and the active social account. A profile handle labels drafts inside Content Manager.

The two projects use different credentials. Content Manager signs the phone in with an emailed code and connects ChatGPT through OAuth. Its image importer accepts a genuine ChatGPT file and persists it under the workspace owner. Its first iOS release follows MediaManager’s private internal TestFlight workflow.

## Run the app

Open `ios/ContentManager.xcodeproj`, choose the **ContentManager** scheme and an iPhone running iOS 17 or later. Tap **Explore example inbox** to try the included drafts and artwork before you connect an account. A signed build can ship with the production URL already filled in. The sample inbox exists only on the device during that session.

Use Node 22 and the checked-in package lock to run the Next.js service.

```sh
nvm use
npm ci
npm test
cp .env.example .env
npm run dev
```

Open `http://127.0.0.1:3000/health` locally. For the production build, run `npm run build` followed by `npm start`. The health endpoint reports that the process responds. Authenticated endpoints need the configured Supabase project. Remote ChatGPT connections use a stable HTTPS URL.

## Deploy from the management account

1. The source repository is `karthicksakkaravarti/ContentManager`. In the separate Content Manager GitHub account, fork or import the source and clone that account's copy. Link the management copy to its own Vercel team. Keep production credentials in the corresponding provider settings.
2. Create a dedicated Supabase project. Under Authentication, enable email authentication, disable new user sign-ups and provision the intended owner as a confirmed user. Configure an email provider that delivers to that address and configure the Magic Link / email login template to display the numeric code using `{{ .Token }}`. Test delivery from the destination mailbox. The Gmail account can receive codes regardless of which SMTP provider sends them.
3. Run the files in `supabase/migrations/` once in filename order on that new project. In the SQL editor, bind the private workspace to the UUID of the owner from Authentication → Users.

   ```sql
   insert into private.content_owner (user_id)
   values ('REPLACE-WITH-THE-OWNER-AUTH-UUID'::uuid);
   ```

4. Import the private repository into the intended Vercel team. Set the root directory to the repository root, framework preset to **Next.js**, and Node.js version to **22**. Use the stable production domain as `PUBLIC_BASE_URL`. Configure the environment values below and deploy. The stable origin must be reachable by both ChatGPT and the iPhone.
5. Set up the Supabase OAuth client, consent screen, database client binding and access-token hook using [the MCP setup guide](docs/mcp.md). Redeploy after setting or changing production environment variables. Finish OAuth in the intended ChatGPT workspace. The ChatGPT client keeps the OAuth client secret.
6. Run `node scripts/check-deployment.mjs https://YOUR-PRODUCTION-ORIGIN` for public route and authentication discovery checks. Then use the real owner to create a draft in ChatGPT and retrieve it on the phone. The public check never signs in or modifies data.
7. Activate the [hourly draft schedule](docs/scheduling.md) for the real X profile and check its first background run. Follow the [iOS signing and distribution guide](docs/ios-release.md) to ship the build through TestFlight. Keep public App Store submission as a separate release decision after device testing.

| Vercel environment variable | Purpose |
| --- | --- |
| `PUBLIC_BASE_URL` | Canonical HTTPS production origin, without a path |
| `SUPABASE_URL` | HTTPS origin of this dedicated Supabase project |
| `SUPABASE_ANON_KEY` | Publishable or legacy anon key for this project |
| `OWNER_EMAIL` | Email of the single pre-provisioned owner |
| `SUPPORT_EMAIL` | Public support and privacy contact. Set this if the owner login email should stay private. |
| `MCP_CLIENT_ID` | Dedicated OAuth client UUID registered for this connection |

No social network credentials are needed by this service. Ordinary API use goes through the caller’s authenticated session and database row policies. The iPhone stores session tokens in Keychain. Imported artwork stays in a private bucket. [Image handoff and limits](docs/images.md)

## Verify the build

- `npm test` runs request, MCP, data, image and sharing integration checks. The composed tests simulate Supabase's remote HTTP API and pass the resulting draft JSON into the actual Swift share model where a Swift compiler is available.
- `psql "$DISPOSABLE_DATABASE_URL" -v ON_ERROR_STOP=1 -f tests/content-policies.sql` runs the migrations and access-policy checks on a **new, empty disposable PostgreSQL database**. It creates local equivalents of Supabase roles and storage tables.
- GitHub Actions runs server checks, database policies and an iPhone simulator test on push or pull request. It produces a test result bundle with screenshots when the simulator test runs.
- Physical iPhone acceptance needs the real invited mailbox, connected ChatGPT workspace, signed TestFlight build and the destination apps. Confirm one image post in the share sheet and one X composer handoff. The app tracks your explicit sharing decision.

## Source map

| Location | Responsibility |
| --- | --- |
| `app/`, `server/` | Next.js route handler, mobile API, OAuth consent, MCP tools and private media |
| `supabase/migrations/` | Owner, profiles, drafts, OAuth binding and private image policies |
| `ios/` | SwiftUI app, images, privacy manifest, Xcode project and UI checks |
| `tests/`, `.github/workflows/` | Domain, integration, database and simulator verification |
| `scripts/`, `docs/` | Local server, deployment checks, production setup and iOS distribution |
