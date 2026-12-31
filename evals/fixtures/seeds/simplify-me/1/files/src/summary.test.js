import assert from 'node:assert/strict'
import { beforeEach, describe, it } from 'node:test'
import { summarize } from './summary.js'
import { clearTasks, createTask } from './tasks.js'

describe('summarize', () => {
  beforeEach(() => clearTasks())

  it('counts all and done tasks', () => {
    createTask('One')
    createTask('Two', { done: true })
    createTask('Three')
    assert.equal(summarize(), '3 tasks, 1 done')
  })

  it('uses the singular for one task', () => {
    createTask('One')
    assert.equal(summarize(), '1 task, 0 done')
  })
})
