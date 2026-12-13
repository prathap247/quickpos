/**
 * Operator commands, run where DATABASE_URL is set:
 *   create-store <store-id> "<Store name>" <owner-email> "<Owner name>"   (password from QP_OWNER_PASSWORD)
 *   devices <store-id>
 *   revoke-device <device-id>
 * Locally: npm run cli -- <command> ...   In the container: node dist/cli.js <command> ...
 */
import { createStore, listDevices, revokeDevice } from './auth/accounts.js';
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
    default:
      console.log('commands: create-store, devices <store-id>, revoke-device <device-id>');
  }
} catch (e) {
  console.error((e as Error).message);
  process.exitCode = 1;
} finally {
  await pool.end();
}
