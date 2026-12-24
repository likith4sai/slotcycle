import { test, expect } from '@playwright/test'

test('local session controls with a simulated Supabase endpoint', async ({ page }) => {
  const scope = crypto.randomUUID()
  const actors = { seeker: crypto.randomUUID(), holder: crypto.randomUUID() }
  let offline=false
  let active = 'seeker', resets = 0, signups = 0
  await page.route('http://127.0.0.1:54321/**', async route => {
    const req = route.request()
    const path = new URL(req.url()).pathname
    const headers = { 'access-control-allow-origin':'*', 'access-control-allow-headers':'*' }
    if (path.endsWith('/signup')) {
      signups++
      return route.fulfill({headers,json:{access_token:'example',refresh_token:'refresh',expires_in:3600}})
    }
    if (path.endsWith('/logout')) return route.fulfill({headers,json:{}})
    expect(req.headers().authorization).toBe('Bearer example')
    expect(req.headers()['content-profile']).toBe('api')
    if (path.endsWith('/marketplace') && offline) return route.fulfill({headers,status:503,json:{}})
    if (path.endsWith('/marketplace')) return route.fulfill({headers,json:{
      wallet:[],offers:[],activity:[],watches:[],alerts:[],demand:{},serverTime:Date.now(),
    }})
    if (path.endsWith('/switch_demo')) {
      expect(req.postDataJSON()).toEqual({ expected_scope:scope,target_actor:actors.holder })
      active='holder'
    } else if (path.endsWith('/reset_demo')) {
      expect(req.postDataJSON()).toEqual({expected_scope:scope})
      resets++
      active='seeker'
    } else expect(path).toBe('/rest/v1/rpc/open_session')
    return route.fulfill({headers,json:{kind:'demo',scope:resets ? crypto.randomUUID() : scope,actors,active,idle_until:'2030-01-01T00:00:00Z'}})
  })
  await page.goto('http://127.0.0.1:4190/')
  await page.getByText('Try demo').click()
  const nav = page.getByRole('navigation', {name:'Marketplace'})
  await expect(nav.getByRole('button',{name:'Discover',exact:true})).toHaveAttribute('aria-current','page')
  await nav.getByRole('button',{name:'Watches',exact:true}).click()
  await expect(nav.getByRole('button',{name:'Watches',exact:true})).toHaveAttribute('aria-current','page')
  await expect(page.getByText('No saved watches')).toBeVisible()
  const click=name=>page.getByRole('button',{name,exact:true}).click()
  await click('Profile')
  await page.getByLabel('Display name').selectOption('Night owl')
  await page.getByLabel('Notify me about new watch matches').uncheck()
  await click('Save preferences')
  await click('New watch')
  await expect(page.getByLabel('Notify me in SlotCycle')).not.toBeChecked()
  await page.getByLabel('Max total (₹)').fill('450')
  await page.reload()
  await click('Watches')
  await click('New watch')
  await expect(page.getByLabel('Max total (₹)')).toHaveValue('450')
  await expect(page.getByRole('dialog')).toHaveAccessibleName('Save a watch')
  await page.keyboard.press('Escape')
  await expect(page.getByRole('button',{name:'New watch'})).toBeFocused()
  await nav.getByRole('button',{name:'Alerts',exact:true}).click()
  await expect(page.getByText('No alerts yet')).toBeVisible()
  expect(await page.locator('html').evaluate(el=>el.scrollWidth<=el.clientWidth)).toBe(true)
  offline=true
  await click('Refresh offers')
  await expect(page.getByText(/Only read-only examples/)).toBeVisible()
  await expect(page.locator('.show')).toHaveCount(6)
  await page.locator('.show').first().click()
  await expect(page.getByRole('button',{name:'Request tickets'})).toHaveCount(0)
  await page.keyboard.press('Escape')
  offline=false
  await click('Try again')
  await expect(nav).toBeVisible()
  await page.getByText('Switch to holder').click()
  await expect(page.getByText(/Private demo · Ticket holder/)).toBeVisible()
  await expect(page.getByText('Profile · Night owl')).toHaveCount(0)
  await expect(page.getByText('No bookings in your wallet')).toBeVisible()
  await page.reload()
  await expect(page.getByText(/Private demo · Ticket holder/)).toBeVisible()
  await page.getByText('Reset demo').click()
  await page.getByText('Cancel').click()
  expect(resets).toBe(0)
  await page.getByText('Reset demo').click()
  await page.getByText('Confirm reset').click()
  await expect(page.getByText(/Private demo · Ticket seeker/)).toBeVisible()
  expect(resets).toBe(1)
  expect(signups).toBe(1)
  await page.getByText('Sign out').click()
  await expect(page.getByText('Try demo')).toBeEnabled()
  await expect(page.getByText(/Private demo/)).toHaveCount(0)
  expect(await page.locator('html').evaluate(el => el.scrollWidth <= el.clientWidth)).toBe(true)
})
