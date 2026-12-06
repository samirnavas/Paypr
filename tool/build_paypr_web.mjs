import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { readdir, readFile, unlink, writeFile } from 'node:fs/promises';
import { join } from 'node:path';

const smoke = process.argv.includes('--guest-smoke');
const url = process.env.SUPABASE_URL ?? '';
const key = process.env.SUPABASE_PUBLISHABLE_KEY ?? '';
if (!smoke) {
  if (!/^https:\/\/[a-z0-9-]+\.supabase\.co$/.test(url)) {
    throw new Error('Set SUPABASE_URL to the HTTPS Supabase project origin.');
  }
  // Reject secret keys and JWTs so a service-role key cannot enter a release.
  if (!/^sb_publishable_[A-Za-z0-9_-]+$/.test(key)) {
    throw new Error('Set SUPABASE_PUBLISHABLE_KEY to a Supabase publishable key.');
  }
}

const flutter = process.platform === 'win32' ? 'flutter.bat' : 'flutter';
function runFlutter(args) {
  const result = spawnSync(flutter, args, {
    stdio: 'inherit',
    shell: process.platform === 'win32',
  });
  if (result.status !== 0) process.exit(result.status ?? 1);
}

runFlutter(['pub', 'get', '--enforce-lockfile']);
runFlutter([
  'build', 'web', '--release', '--no-pub', '--no-web-resources-cdn',
  '--pwa-strategy=none', '--no-source-maps',
  ...(smoke ? ['--dart-define=SUPABASE_URL='] : [
    `--dart-define=SUPABASE_URL=${url}`,
    `--dart-define=SUPABASE_PUBLISHABLE_KEY=${key}`,
  ]),
]);

const output = 'build/web';
for (const name of ['flutter_service_worker.js', 'sql-wasm.js', 'sql-wasm.wasm']) {
  try {
    await unlink(join(output, name));
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }
}
const resources = {};
async function addFiles(directory, prefix = '') {
  const entries = await readdir(directory, { withFileTypes: true });
  for (const entry of entries.sort((a, b) => a.name.localeCompare(b.name))) {
    const path = join(directory, entry.name);
    const name = `${prefix}/${encodeURIComponent(entry.name)}`;
    if (entry.isDirectory()) {
      await addFiles(path, name);
    } else if (!/\.(map|symbols|br|gz)$/.test(entry.name) &&
        !entry.name.startsWith('.') && entry.name !== 'paypr-service-worker.js' &&
        !/^\/(canvaskit\/)?(skwasm|wimp)/.test(name)) {
      const hash = createHash('sha256').update(await readFile(path)).digest('base64');
      resources[name] = `sha256-${hash}`;
    }
  }
}
await addFiles(output);
const worker = await readFile('tool/paypr-service-worker.js', 'utf8');
const manifest = JSON.stringify(resources);
const version = createHash('sha256').update(manifest).update(worker).digest('hex');
await writeFile(join(output, 'paypr-service-worker.js'),
  `const version = ${JSON.stringify(version)};\nconst resources = ${manifest};\n${worker}`,
);
console.log(`Paypr offline shell ${version.slice(0, 12)} contains ${Object.keys(resources).length} files.`);
