import assert from 'node:assert/strict'
import { beforeEach, describe, it } from 'node:test'
import { clearTasks, countOpen, createTask, listTasks } from './tasks.js'

describe('tasks', () => {
  beforeEach(() => clearTasks())

  it('creates a task with a trimmed title', () => {
    const task = createTask('  Buy milk ')
    assert.equal(task.title, 'Buy milk')
    assert.equal(task.done, false)
  })

  it('rejects an empty title', () => {
    assert.throws(() => createTask('  '), /needs a title/)
  })

  it('lists tasks in the order they were created', () => {
    createTask('One')
    createTask('Two')
    assert.deepEqual(listTasks().map((task) => task.title), ['One', 'Two'])
  })

  it('counts only open tasks', () => {
    assert.equal(countOpen(), 0)
    createTask('One')
    createTask('Two', { done: true })
    assert.equal(countOpen(), 1)
  })
})
