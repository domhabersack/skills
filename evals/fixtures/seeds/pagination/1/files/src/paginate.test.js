import assert from 'node:assert/strict'
import { describe, it } from 'node:test'
import { page, pageCount } from './paginate.js'

describe('paginate', () => {
  const items = Array.from({ length: 25 }, (_, index) => index + 1)

  it('counts a partly filled last page', () => {
    assert.equal(pageCount(25, 10), 3)
  })

  it('returns the items of a page', () => {
    assert.deepEqual(page(items, 1, 10), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    assert.deepEqual(page(items, 3, 10), [21, 22, 23, 24, 25])
  })
})
