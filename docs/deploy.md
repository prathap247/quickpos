# Putting the server online

The server (`apps/api`) is one Docker container plus a PostgreSQL database.
Everything is configured with environment variables, so the same image runs
on a free host for testing and on Azure for go-live.

| Variable | Needed | What |
| --- | --- | --- |
| `DATABASE_URL` | yes | PostgreSQL connection string. Paste it into the host's settings only. Never commit it or send it in chat. |
| `PORT` | no | Port to listen on (default 3000; most hosts set it). |
| `TRUST_PROXY` | no | `true` (the default in the image) behind a host's load balancer, so login limits see the real address. |
| `MIGRATE_ON_START` | no | `false` to stop the server applying database changes when it starts. |

Health check: `GET /health` returns `{"ok":true}` when the server and database answer.

## 1. Testing (free)

1. **Database:** create a project at Neon in the **AWS Sydney (ap-southeast-2)** region. Copy its connection string (it ends with `?sslmode=require`).
2. **Server:** on a container host (for example Railway), create a service from the GitHub repo `prathap247/quickpos`, set the root directory to `apps/api` so it builds the `Dockerfile`, and add `DATABASE_URL` in the service's variables. Give it a public https address.
3. **Check:** open `https://<your-address>/health`.
4. **Create the first store and owner** from the host's shell (or your computer with `DATABASE_URL` set):

   ```sh
   QP_OWNER_PASSWORD='a long password' node dist/cli.js create-store corner-mart "Corner Mart" owner@example.com "Owner Name"
   # on your computer: cd apps/api && QP_OWNER_PASSWORD=... npm run cli -- create-store ...
   ```

   **Testing on a Mac:** download `QuickPOS-mac.zip` from the repo's *mac-latest* release (or the *Mac till app* workflow run), unzip it, run `xattr -cr ~/Downloads/QuickPOS.app` once (the build is unsigned), then open it.

5. **Connect a till:** on the register, tap the cloud icon, enter the server address, the owner's email and password, and a name for the till. The till gets its own key; the password is not saved on it.

Free plans can pause when idle, so the first sync after a quiet spell may take a few seconds. The register does not wait for it.
6. **See sales:** open `https://<your-address>/owner` on any phone or computer and sign in with the owner's email and password.

## 2. Go-live on Azure (Australia East, Sydney)

1. **Database:** Azure Database for PostgreSQL, Flexible Server, in Australia East. Allow connections from the app only.
2. **Copy the data:** `pg_dump` from Neon and `pg_restore` into Azure (stop syncing for a few minutes while you do it, or accept a short retry; tills keep selling and resend).
3. **Server:** Azure Container Apps (or App Service for Containers) from the same `apps/api/Dockerfile`, with `DATABASE_URL` pointing at Azure. Ingress on, target port 3000.
4. **Tills:** if you use your own domain, point it at Azure and nothing changes on the tills. Otherwise disconnect and reconnect each till with the new address on the Sync screen.

## Operating

- List a store's tills: `node dist/cli.js devices <store-id>`
- Block a lost or stolen till: `node dist/cli.js revoke-device <device-id>`. Its sales stay on the till until it is connected again.
- Logs never contain passwords or till keys (they are redacted).
- Owner forgot their password: `QP_OWNER_PASSWORD='new long password' node dist/cli.js reset-password owner@example.com`. Owners can also change their email and password themselves under **Account** on the owner page. Tills stay connected either way.
- Change an owner's email: `node dist/cli.js change-email old@example.com new@example.com`.

## Low stock email

The owner page can email a daily list of what is out or running low. The server sends it through [Resend](https://resend.com) (free for up to 3,000 emails a month), over HTTPS, because Railway and many hosts block normal email (SMTP) ports.

1. Sign up at resend.com and create an API key with "Sending access".
2. To send to any address you need your own domain: add it under **Domains** in Resend and add the DNS records it shows. Until then you can only send to the email you signed up with, from `onboarding@resend.dev`, which is fine for testing.
3. In Railway (or Azure later), add two variables to the API service. Paste the key only there, never in chat or a screenshot:
   - `RESEND_API_KEY`: the key (starts with `re_`).
   - `ALERT_FROM_EMAIL`: who it comes from, e.g. `QuickPOS <alerts@yourshop.com.au>`, or `QuickPOS <onboarding@resend.dev>` for testing.
   - Optional `PUBLIC_URL`: the server's address for the "Open stock" button. On Railway it is filled in for you.
4. Redeploy, then on the owner **Stock** page fill in **Send to**, pick the time and press **Send a test email now**. **Last emails** shows whether it went, and the error if it did not.

The server checks every 5 minutes and sends each shop's email once a day after its chosen hour. With the variables missing, the page says email is not set up and nothing is sent.

The same Resend setup also emails purchase orders to suppliers (**Orders → Email to supplier**).

## Owner "Ask" box

The owner site's **Ask** page answers questions such as "best sellers this month" or "what is running low" from the shop's own sales and stock, using Claude (model `claude-opus-5-5`). It can only read figures through four fixed, store-only lookups; it cannot change anything.

1. Sign in at console.anthropic.com, add billing, and create an API key.
2. Add `ANTHROPIC_API_KEY` to the API service in Railway (or Azure later). Paste it only there.
3. Redeploy. Without the variable the page says Ask is not switched on.

Each question costs a few cents. If Claude declines a question for safety reasons, the server retries on a fallback model automatically (`fallbacks: "default"`).

## Card machine (Linkly or Tyro) and customer display

- **Linkly**: on each till, ⋮ → Store and printer → Card machine → Linkly. Enter the Linkly Cloud username and password from the shop's bank or Linkly, and the pair code the PIN pad shows in its pairing menu. Only the pairing secret is kept on the till. Until it is paired, the till works as a standalone machine. Before selling QuickPOS with Linkly you need Linkly's POS accreditation and a real test on a PIN pad; tick **Linkly test system** while testing.
- **Tyro**: on an Android, iPhone or Mac till, ⋮ → Store and printer → Card machine → Tyro. Type the merchant ID (MID) and terminal ID (TID) from Tyro, open the terminal's integrated EFTPOS pairing menu, then tap **Pair terminal**. The till keeps the integration key the terminal gives back. It runs Tyro's iClient script in a hidden WebView, so the till needs the internet. Windows tills and the web preview stay standalone. Before selling QuickPOS with Tyro, apply for Tyro's POS accreditation to get the QuickPOS API key (type it in **QuickPOS API key**) and test on Tyro's terminal simulator: tick **Tyro test system** and use the MID and TID Tyro's integration support team gives you. Surcharging is always off (banned in Australia from 1 October 2026). Phone orders are keyed on the terminal.
- **Customer display**: turn on **Customer display** on the till, then open `http://<till address>:8765` on a tablet on the same Wi-Fi (the address shows on the settings screen). Needs the Windows, Mac or Android app, not the web preview.

## Backups

Two layers, so one mistake never loses a shop's sales:

1. **The database's own restore.** Neon and Azure Database for PostgreSQL can both restore to an earlier point in time. Check how far back your plan goes (free plans keep only a short window; set Azure's backup retention to at least 7 days).
2. **A nightly copy you hold.** The *Nightly backup* workflow (`.github/workflows/backup.yml`) runs `pg_dump` every night at 2 am Sydney time, encrypts it, and keeps it for 30 days as a private download on the workflow run. It does nothing until you add two repository secrets (GitHub → Settings → Secrets and variables → Actions):
   - `BACKUP_DATABASE_URL`: the database connection string (paste it there only).
   - `BACKUP_PASSPHRASE`: a long passphrase. Keep it somewhere safe outside GitHub: without it the backups cannot be opened.

   To restore: download the `.dump.gpg` file from a run, then
   `gpg --decrypt quickpos.dump.gpg > quickpos.dump` and `pg_restore --clean --no-owner -d "$DATABASE_URL" quickpos.dump`.
   Try a restore into a spare database once before go-live.

The tills are a third copy: every sale stays on the till and is resent if the server ever lost it.

## Go-live checklist

- [ ] Server on Azure (section 2) with backups on, and a restore tried once.
- [ ] Store created; owner changed the password from the one used in testing.
- [ ] On each till: **Store and printer** filled in (name, ABN, address, logo), printer test slip printed, cash drawer opens, card machine set to **Standalone** (any machine) until a connected machine is added.
- [ ] Owner PIN changed from 1234; each staff member has their own PIN.
- [ ] Products imported, prices and costs checked on the owner page **Products** tab.
- [ ] One test sale of each kind (cash, card, split, refund) and an **End of day**, then check them on the owner page.
- [ ] Auto-lock set (5 minutes by default).
- [ ] Low stock email: Resend key and own domain set up, owner's address saved on the Stock page, test email received.

## Till apps

| Device | Download (latest test build) | First run |
| --- | --- | --- |
| Windows PC | *windows-latest* release: `QuickPOS-windows.zip` | Unzip to a folder (e.g. `C:\QuickPOS`) and run `QuickPOS.exe`. Unsigned: choose More info → Run anyway. |
| Android tablet or touchscreen | *android-latest* release: `QuickPOS-android.apk` | Allow installing apps from the browser or file manager, open the APK. |
| Mac | *mac-latest* release: `QuickPOS-mac.zip` | Unzip, run `xattr -cr ~/Downloads/QuickPOS.app` once. |

These are test builds. Before selling them to shops, sign them (a Windows code-signing certificate, an Apple Developer ID, and a private Android upload key, or publish through Google Play) so the security warnings go away.
