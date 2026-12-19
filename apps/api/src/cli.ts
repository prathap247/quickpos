/**
 * Operator commands, run where DATABASE_URL is set:
 *   create-store <store-id> "<Store name>" <owner-email> "<Owner name>"   (password from QP_OWNER_PASSWORD)
 *   devices <store-id>
 *   revoke-device <device-id>
 *   reset-password <owner-email>                         (new password from QP_OWNER_PASSWORD)
 *   change-email <old-email> <new-email>
 * Locally: npm run cli -- <command> ...   In the container: node dist/cli.js <command> ...
 */
import { changeEmail, createStore, listDevices, revokeDevice, setPassword } from './auth/accounts.js';
import { createPool } from './db/pool.js';
import { migrate } from './db/migrate.js';

const [cmd, ...args] = process.argv.slice(2);
const pool = createPool();
try {
  await migrate(pool);
  switch (cmd) {
    case 'create-store': {
      const [storeId, storeName, ownerEmail, ownerName] = args;
      const password = process.env.QP_OWNER_PASSWORD;
      if (!storeId || !storeName || !ownerEmail || !ownerName || !password) {
        throw new Error('usage: QP_OWNER_PASSWORD=... create-store <store-id> "<Store name>" <owner-email> "<Owner name>"');
      }
      await createStore(pool, { storeId, storeName, ownerEmail, ownerName, password });
      console.log(`Store ${storeId} created. ${ownerEmail} can now connect tills.`);
      break;
    }
    case 'devices':
      console.table(await listDevices(pool, args[0] ?? ''));
      break;
    case 'revoke-device':
      console.log((await revokeDevice(pool, args[0] ?? '')) ? 'Blocked.' : 'No active device with that id.');
      break;
    case 'reset-password': {
      const password = process.env.QP_OWNER_PASSWORD;
      if (!args[0] || !password) throw new Error('usage: QP_OWNER_PASSWORD=... reset-password <owner-email>');
      console.log((await setPassword(pool, args[0], password)) ? 'Password changed. The owner page signs in again; tills stay connected.' : 'No owner with that email.');
      break;
    }
    case 'change-email': {
      if (!args[0] || !args[1]) throw new Error('usage: change-email <old-email> <new-email>');
      const r = await changeEmail(pool, args[0], args[1]);
      console.log({ ok: 'Email changed.', 'not-found': 'No owner with that email.', taken: 'Another account uses that email.', invalid: 'That is not an email address.' }[r]);
      if (r !== 'ok') process.exitCode = 1;
      break;
    }
    default:
      console.log('commands: create-store, devices <store-id>, revoke-device <device-id>, reset-password <email>, change-email <old> <new>');
  }
} catch (e) {
  console.error((e as Error).message);
  process.exitCode = 1;
} finally {
  await pool.end();
}
