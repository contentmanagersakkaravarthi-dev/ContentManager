# Attach a ChatGPT image to a draft

Create or select the image in ChatGPT, then ask it to attach the file to a new draft. For example:

> Generate a simple square illustration of the AI news in our draft. Import the resulting file through Content Manager. Save the draft for my X profile with the returned image URL and the verified primary-source URL.

The connection exposes `import_image`. ChatGPT passes a real file reference into its `file` argument. The service downloads it during the call and returns a durable, private `image_url`. Pass that URL to `create_draft` alongside the text and optional source link. The image stays available after the original ChatGPT download URL expires. Reimporting identical bytes resolves to the same image. [ChatGPT file parameters](https://developers.openai.com/plugins/reference)

## Deployment

Apply `001_content.sql`, `002_mcp_oauth.sql` and then `202612010004_images.sql`, in that order, in the application's dedicated Supabase project. The image migration creates the private `content-manager-images` bucket and its object-access policies. The backend uses the existing publishable key and the signed-in owner's access token. An authorized MCP session may insert an object at the owner's digest-based path. The iPhone fetches the private bytes from the same deployment with its mobile session. [Supabase private storage](https://supabase.com/docs/guides/storage/serving/downloads)

PNG, JPEG and WebP files up to 4 MiB are supported. The service checks the transferred byte count, file signature and declared type. If a generated PNG exceeds the limit, export it as a smaller PNG, JPEG or WebP and import that file.

The importer accepts direct HTTPS file links on port 443 across regional and provider hostnames. Each download resolves the hostname, checks every DNS answer for a public network address and opens a new TLS connection to a checked address using the original hostname. The request carries only image format headers. Redirects and compressed transfers are declined. If the URL has expired or redirects, reattach the file in ChatGPT to obtain a fresh direct link. The source transfer has a 15-second deadline.

An existing stable public HTTPS image can also be supplied directly as the draft's `image_url`. Its availability then depends on the external host.

## Verify the mobile handoff

1. Open the saved draft on the signed-in iPhone and view the image.
2. Open the system share sheet and select an installed receiving app that accepts images. Confirm the preview contains the picture. Receiving apps decide which text accompanies a picture; the draft screen includes a copy action for the caption.
3. Keep or cancel the composer for a test. For a real post, confirm the target account, finish posting there, then mark the draft shared in Content Manager. The X text/link intent and the system image share are separate actions. [X Web Intent](https://docs.x.com/x-for-websites/post-button/guides/web-intent)
