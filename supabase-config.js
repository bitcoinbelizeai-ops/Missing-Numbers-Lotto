// Missing Numbers: Supabase settings for the account pages.
// Fill in the two values below with Notepad, then save.
//
// Where to find them: supabase.com -> your missing-numbers project ->
//   Project Settings (gear icon) -> API Keys     -> "Publishable key" (starts sb_publishable_)
//   Project Settings (gear icon) -> Data API      -> "Project URL"     (ends .supabase.co)
//
// Both are PUBLIC by design (every visitor's browser uses them), so they are safe in this file.
// NEVER put the "Secret key" (sb_secret_...) or "service_role" key or the database password here.

window.MN_SUPABASE = {
  url: 'https://koglalbdkewohvnwhlag.supabase.co',
  key: 'sb_publishable_iB1Gb-E_MmE-JbFp0FrhZg_td-VV-uo',
  // Cloudflare Turnstile "you are a person" check. Paste the SITE key here (public). Empty = check is off.
  // Turn it on in this order: this key, then the security header in Cloudflare, then Supabase > Authentication > Attack Protection.
  turnstile: '',
  termsVersion: '2026-11'
};