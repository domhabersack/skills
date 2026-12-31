import assert from 'node:assert/strict'
import { describe, it } from 'node:test'
import { sortByDueDate } from './sort.js'

describe('sortByDueDate', () => {
  it('puts earlier due dates first', () => {
    const tasks = [{ title: 'Later', dueDate: new Date('2026-12-02') }, { title: 'Sooner', dueDate: new Date('2026-12-01') }]
    assert.deepEqual(sortByDueDate(tasks).map((task) => task.title), ['Sooner', 'Later'])
  })
})
