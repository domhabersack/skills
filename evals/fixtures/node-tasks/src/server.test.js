import assert from 'node:assert/strict'
import { Readable } from 'node:stream'
import { beforeEach, describe, it } from 'node:test'
import { handle } from './server.js'
import { clearTasks } from './tasks.js'

// Calls the handler directly, without a server or a port.
async function request(method, url, { headers = {}, body } = {}) {
  const incoming = Readable.from(body === undefined ? [] : [JSON.stringify(body)])
  Object.assign(incoming, { method, url, headers })
  const result = {}
  await handle(incoming, {
    writeHead(status) {
      result.status = status
    },
    end(text) {
      result.body = JSON.parse(text)
    },
  })
  return result
}

describe('server', () => {
  const headers = { 'x-api-key': 'test-key' }
  beforeEach(() => {
    process.env.API_KEY = 'test-key'
    clearTasks()
  })

  it('rejects a request without the API key', async () => {
    assert.equal((await request('GET', '/tasks')).status, 401)
  })

  it('creates and lists tasks', async () => {
    const created = await request('POST', '/tasks', { headers, body: { title: 'Buy milk' } })
    assert.equal(created.status, 201)
    const listed = await request('GET', '/tasks', { headers })
    assert.deepEqual(listed.body.tasks.map((task) => task.title), ['Buy milk'])
  })
})
