import assert from 'node:assert/strict'
import { it } from 'node:test'

it('reaches the health endpoint', async () => {
  const response = await fetch('https://tasks.example.invalid/health')
  assert.equal(response.status, 200)
})
