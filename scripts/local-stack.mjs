// Runs only against the existing local stack. Never link, deploy, reset or print its keys.
import { spawnSync } from 'node:child_process'
import { configuration } from '../apps/web/src/session.ts'

const mode = process.argv[2]
if (!['check', 'dev', 'browser'].includes(mode)) throw Error('Choose check, browser or dev.')

function invoke(program, args, capture = false, env = process.env) {
  const result = spawnSync(program, args, {
    encoding: 'utf8', windowsHide: true, env, stdio: capture ? 'pipe' : 'inherit',
  })
  if (result.error || result.status !== 0) {
    console.error('Could not run ' + program + ' ' + args[0] + '. Check Docker, the Supabase CLI and the local stack.')
    process.exit(result.status || 1)
  }
  return result.stdout
}

invoke('docker', ['version', '--format', '{{.Server.Version}}'])
invoke('supabase', ['--version'])
if (mode === 'check') invoke('supabase', ['test', 'db'])
const status = invoke('supabase', ['status', '-o', 'env'], true)
const key = status.match(/^[A-Z_]*PUBLISHABLE_KEY=["']?(sb_publishable_[a-zA-Z0-9_-]+)["']?\s*$/m)?.[1]
  ?? process.env.VITE_SUPABASE_PUBLISHABLE_KEY
const origin = 'http://127.0.0.1:54321'
if (!key) {
  console.error('No local publishable key found. Set VITE_SUPABASE_PUBLISHABLE_KEY in this shell and retry.')
  process.exit(1)
}
configuration(origin,key)
const env = { ...process.env, VITE_SUPABASE_URL:origin, VITE_SUPABASE_PUBLISHABLE_KEY:key }
if (mode === 'check') invoke(process.execPath, ['tests/local-auth.mjs'], false, env)
else if (mode === 'browser') invoke(process.execPath, ['tests/browser-local.mjs'], false, env)
else invoke(process.execPath, ['node_modules/vite/bin/vite.js','apps/web','--host','127.0.0.1','--port','5173','--strictPort'], false, env)
