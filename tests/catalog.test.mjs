import { test } from 'node:test'
import assert from 'node:assert/strict'
import { cutoff, sampleShows, showDay, showTime, findShows, price } from '../apps/web/src/catalog.ts'

const now = Date.parse('2026-12-31T08:00:00Z')
const shows = sampleShows(now)

test('future fixtures use Hyderabad local day across year boundaries', () => {
  assert.equal(new Date(shows[0].startsAt).toISOString(), '2026-12-31T10:30:00.000Z')
  assert.match(showDay(shows[2].startsAt), /1 Jan/)
  assert.match(showTime(shows[0].startsAt), /4:00 PM/)
  assert.equal(new Set(shows.map(s => s.id)).size, shows.length)
})
test('a new sample session never starts with a listing inside the cutoff', () => {
  const at = shows[0].startsAt - cutoff
  assert.ok(sampleShows(at).every(s => s.startsAt - cutoff > at))
})
test('an existing session removes a listing exactly at its cutoff', () => {
  const at = shows[0].startsAt - cutoff
  assert.equal(findShows(shows, '', '', '', at - 1).length, 6)
  assert.equal(findShows(shows, '', '', '', at).length, 5)
})
test('filters intersect and never split a seat bundle', () => {
  const result = findShows(shows, '  TeLuGu ', showDay(shows[0].startsAt), '2', now)
  assert.deepEqual(result.map(s => s.id), ['a'])
  assert.deepEqual(findShows(shows, 'Wild Bloom', '', '2', now), [])
  assert.equal(findShows(shows, 'jubilee', '', '', now).length, 2)
})
test('ordered results leave source order unchanged', () => {
  const reversed = [...shows].reverse()
  assert.deepEqual(findShows(reversed, '', '', '', now), shows)
  assert.equal(reversed[0].id, 'f')
})
test('prices are bundle totals in integer paise', () => {
  assert.equal(price(29950), '₹299.5')
  assert.equal(price(60000), '₹600')
  assert.ok(shows.every(s => Number.isSafeInteger(s.totalPaise) && s.totalPaise > 0))
})
