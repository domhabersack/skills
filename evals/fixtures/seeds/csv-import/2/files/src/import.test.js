import assert from 'node:assert/strict'
import { beforeEach, describe, it } from 'node:test'
import { importCsv } from './import.js'
import { clearTasks, listTasks } from './tasks.js'

describe('importCsv', () => {
  beforeEach(() => clearTasks())

  it('creates a task for each row', () => {
    const result = importCsv('title,due_date,done\nBuy milk,2026-12-01,\nCall Sam,,\nPay rent,2026-12-03,true\n')
    assert.equal(result.imported, 3)
    assert.deepEqual(listTasks().map((task) => task.title), ['Buy milk', 'Call Sam', 'Pay rent'])
  })

  it('marks a row done when done is true', () => {
    importCsv('title,due_date,done\nPay rent,,true\n')
    assert.equal(listTasks()[0].done, true)
  })
})
