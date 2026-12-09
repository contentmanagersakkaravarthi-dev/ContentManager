const escape = (value) => String(value).replace(/[&<>"']/g, c => ({ "&":"&amp;", "<":"&lt;", ">":"&gt;", '"':"&quot;", "'":"&#39;" })[c]);

export function publicPage(path, env) {
  const supportEmail = env.SUPPORT_EMAIL || "";
  const contact = /^[^\s@<>"]+@[^\s@<>"]+\.[^\s@<>"]+$/.test(supportEmail)
    ? '<a href="mailto:' + escape(encodeURI(supportEmail)) + '">' + escape(supportEmail) + '</a>'
    : "your Content Manager administrator";
  const pages = {
    "/": {
      title: "Content Manager",
      body: '<p>Your private draft inbox for iPhone.</p><p>Create a draft in ChatGPT, review it on your phone and open your chosen app when you’re ready to post.</p>',
    },
    "/support": {
      title: "Support",
      body: '<p>For help with Content Manager, contact ' + contact + '.</p><h2>Connecting the iPhone app</h2><p>Enter the app API key provided by your administrator. If you need a replacement key, contact ' + contact + '.</p><h2>Finding and sharing drafts</h2><p>Open a profile to browse its drafts. Pull down to refresh. Choose a draft to open the X composer or the iPhone share sheet. If the destination omits the caption, use Copy post text and paste it there. After you post, return to the draft and mark it shared.</p><h2>Privacy and deletion requests</h2><p>For access, correction or deletion of your data, contact ' + contact + '.</p>',
    },
    "/privacy": {
      title: "Privacy policy",
      body: '<p>Content Manager is a private inbox for social post drafts. For privacy questions, contact ' + contact + '.</p><h2>Information used</h2><p>The service stores the operator’s account email and ID, profile names and handles, draft text, source links, image references or uploaded images, timestamps and the status you select. These are used to verify access, organise your inbox and prepare posts.</p><p>If you turn on Ready draft notifications, the service keeps an app-specific device identifier and an Apple push token. Apple uses the token to deliver an alert with the profile name and draft title to your device. Content Manager uses the registration for draft notifications and removes it when your iPhone reports that you turned them off.</p><h2>Where it goes</h2><p>Vercel hosts the service. Supabase handles authentication, draft storage and uploaded images. Hosting and authentication providers may process technical request data, including IP addresses and timestamps. When you use the ChatGPT connection, it can read your profiles and drafts and save content under your authorisation.</p><p>Opening a source or loading a linked external image contacts that website. Copy post text uses the device clipboard. Opening X passes the prepared text and link to the composer. Choosing a destination in the share sheet gives that app the items you select. Each destination applies its own privacy practices.</p><h2>Retention and control</h2><p>The app stores its access key in the iPhone Keychain and removes it when you disconnect. Drafts and uploaded images remain in Content Manager until removed by the operator. Archiving changes where a draft appears. Contact ' + contact + ' for access or deletion requests. Infrastructure backups follow the providers’ retention settings.</p><p>The app includes no advertising or analytics SDKs and does not track activity across other companies’ apps.</p>',
    },
  };
  const page = pages[path];
  if (!page) return null;
  const body = '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light dark"><link rel="icon" href="/icon.png"><title>' + page.title + ' · Content Manager</title><style>body{background:#f7f4ef;color:#221c31;margin:0;font:17px/1.6 -apple-system,BlinkMacSystemFont,system-ui,sans-serif}main{max-width:42rem;margin:auto;padding:clamp(2rem,7vw,6rem) 1.4rem}img{border-radius:16px}h1{font-size:clamp(2.4rem,8vw,3.5rem);line-height:1.05;letter-spacing:-.055em}h2{font-size:1.16rem;margin:2rem 0 .3rem}p{margin:.7rem 0}a{color:inherit;text-underline-offset:.22em}nav{border-top:1px solid #aaa;padding-top:.8rem;margin-top:2rem;display:flex;gap:1.2rem}@media(prefers-color-scheme:dark){body{background:#17131e;color:#efe9e0}}</style></head><body><main><a href="/" aria-label="Content Manager home"><img src="/icon.png" alt="" width="64" height="64"></a><h1>' + page.title + '</h1>' + page.body + '<nav aria-label="About"><a href="/privacy">Privacy</a><a href="/support">Support</a></nav></main></body></html>';
  return new Response(body, { headers: {
    "Content-Type":"text/html; charset=utf-8", "Cache-Control":"no-store", "Referrer-Policy":"no-referrer",
    "Content-Security-Policy":"default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  }});
}
