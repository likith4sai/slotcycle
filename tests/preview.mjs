import { createServer, preview } from 'vite'

export default async function startPreview(config) {
  const url = new URL(config.projects[0].use.baseURL)
  const server = await preview({
    root: 'apps/web',
    preview: { host: url.hostname, port: Number(url.port), strictPort: true },
  })
  // The second loopback server uses a fake publishable key. Its Auth and RPC
  // requests are intercepted in Playwright before they reach a network service.
  try {
    const demo = await createServer({
      root: 'apps/web',
      envFile: false,
      server: { host: url.hostname, port: 4190, strictPort: true },
      define: {
        'import.meta.env.VITE_SUPABASE_URL': JSON.stringify('http://127.0.0.1:54321'),
        'import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY': JSON.stringify('sb_publishable_ui_fixture'),
        'import.meta.env.VITE_GOOGLE_LOGIN': JSON.stringify('false'),
      },
    })
    await demo.listen()
    return async () => { await Promise.all([demo.close(), server.close()]) }
  } catch (error) {
    await server.close()
    throw error
  }
}
