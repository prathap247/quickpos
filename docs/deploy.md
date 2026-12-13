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
- Back up the database daily (Neon and Azure both do point-in-time restore).
