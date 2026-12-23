// Opt-in integration test only. Use a fresh, local Supabase stack with fictional data.
import { chromium, expect } from '@playwright/test'
import { createServer } from 'vite'
import { configuration } from '../apps/web/src/session.ts'

if (!configuration(process.env.VITE_SUPABASE_URL, process.env.VITE_SUPABASE_PUBLISHABLE_KEY))
  throw Error('Use the local-stack browser command.')

const server = await createServer({
  root: 'apps/web',
  envFile: false,
  server: { host:'127.0.0.1', port:4191, strictPort:true },
})
let browser
try {
  await server.listen()
  browser = await chromium.launch()
  const start = async width => {
    const context = await browser.newContext({ viewport:{ width, height:850 } })
    const page = await context.newPage()
    await page.goto('http://127.0.0.1:4191/')
    await page.getByRole('button', { name:'Try demo' }).click({ timeout:30000 })
    await expect(page.getByText('Private demo · Ticket seeker')).toBeVisible({timeout:15000})
    return page
  }
  const [a,b] = await Promise.all([start(390),start(1280)])
  const click = (page,name) => page.getByRole('button',{name,exact:true}).click({timeout:15000})
  const check = (page,role) => expect(page.getByText('Private demo · Ticket ' + role)).toBeVisible({timeout:15000})
  await click(a,'Switch to holder')
  await check(a,'holder')
  await Promise.all([a.reload(), b.reload()])
  await Promise.all([check(a,'holder'), check(b,'seeker')])
  await click(b,'Switch to holder')
  await check(b,'holder')
  await click(a,'Reset demo')
  await click(a,'Confirm reset')
  await check(a,'seeker')
  await b.reload()
  await check(b,'holder')
  await click(a,'Sign out')
  await expect(a.getByText('Try demo')).toBeEnabled()
  await a.reload()
  await expect(a.getByText('Try demo')).toBeEnabled()
  await b.reload()
  await check(b,'holder')
  await click(b,'Sign out')
  await expect(b.getByText('Try demo')).toBeEnabled()
  console.log('PASS: two real Chromium contexts, distinct roles, reload, reset and logout isolation')
} finally {
  await browser?.close()
  await server.close()
}
