# NightSky report inbox

The [owner dashboard](https://nightsky-inbox.vercel.app) and its API run in the `nightsky-inbox` Vercel project. This directory deploys independently of the astronomy API and marketing site. Only the sign-in page, static assets and submission endpoint are public. There is no signup, email forwarding or password reset endpoint.

## Sign in

Use the single username `hsalpha-code`. This is a standalone account with its own generated password. The original Windows profile stores the credential in `%LOCALAPPDATA%\NightSky\inbox.xml` using [Windows user and machine encryption](https://learn.microsoft.com/powershell/module/microsoft.powershell.utility/export-clixml). To copy it from the project root in PowerShell, run

```powershell
.\inbox\Copy-InboxPassword.ps1
```

The helper clears the current clipboard after 45 seconds if unchanged. Clipboard history and sync can keep copies. On a shared system, use a trusted password manager and avoid clipboard history. Keep a private backup. A new login replaces the previous session. Sessions expire in eight hours, and signing out revokes the stored session. If a new login replaces yours, refreshing requires you to sign in again.

Refresh to see new submissions. Filters and counts apply to the reports loaded so far. Load older reports in groups of 20. Resolving and reopening are reversible. Deleting permanently removes the selected report.

## Contract and privacy

- `POST /api/reports` accepts JSON with `kind` equal to `bug` or `feedback`, a nonblank `message` of at most 4,000 UTF-16 code units and an optional integer `rating` from 1 through 5 for feedback. Additional fields are rejected. The request body limit is 25,000 bytes. A 201 response confirms storage.
- Reports contain text supplied by users. Treat them as untrusted. The UI renders plain text. The service adds a random-suffixed ID, timestamp and resolved flag. No app-generated contact, location, photo or device identifier is saved. Hosting infrastructure can process IP addresses and request metadata.
- [Private Vercel Blob](https://vercel.com/docs/vercel-blob/private-storage) in Mumbai stores one object per report. Each has a 60-day lifetime. Edits retain the remaining lifetime rounded up to a whole day. Sessions use a separate private object. Report listing, status changes and deletion require the authenticated session. Writes from the dashboard require a matching Origin.
- Production's [Vercel firewall rule](https://vercel.com/docs/vercel-firewall/vercel-waf/rate-limiting) limits **all POSTs** together to 12 per IP per 300 seconds. This setting lives in Vercel and must be recreated for a new project. Shared IPs can reach the limit. Monitor usage if submissions grow.

## Maintain

Use Node 26. Run `npm ci --ignore-scripts`, `npm test`, `node --check public/app.js` and `npm audit` here. The tests use an in-memory store. The Zod override patches a transitive dependency of the Blob SDK. Recheck it when upgrading the SDK.

The production project needs a private Blob connection (`BLOB_READ_WRITE_TOKEN`) and a sensitive `ADMIN_VERIFIER`. The verifier uses a random salt and scrypt. Without it, the API fails closed. To replace a lost password, generate a fresh high-entropy password in a password manager, then from this directory use a hidden PowerShell prompt to update only the linked inbox project's verifier.

```powershell
vercel link --project nightsky-inbox --scope hsalpha-code --yes
$new = Get-Credential -UserName hsalpha-code -Message 'Enter the new random inbox password'
$key = $new.GetNetworkCredential().Password | node --input-type=module -e 'import { verifier } from "./lib/password.js"; import { readFileSync } from "node:fs"; console.log(await verifier(readFileSync(0,"utf8").trim()))'
if ($key -cnotmatch '^[a-f0-9]{32}\.[a-f0-9]{128}$') { throw 'No verifier generated' }
$key | vercel env add ADMIN_VERIFIER --environment production --sensitive --force --yes
if ($LASTEXITCODE -ne 0) { throw 'Verifier update failed' }
vercel deploy --prod
```

Use a random ASCII password with no surrounding spaces, at most 128 characters. Confirm the new login before replacing the local encrypted credential with `$new | Export-Clixml -Path "$env:LOCALAPPDATA\NightSky\inbox.xml"`. Keep old deployments protected. A rollback can also restore the old verifier. Never include credentials, private reports or session cookies in source, build arguments or issue trackers.
