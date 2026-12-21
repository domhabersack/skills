import { createServer } from 'node:http'
import { isAuthorized } from './auth.js'
import { createTask, listTasks } from './tasks.js'

function reply(response, status, body) {
  response.writeHead(status, { 'content-type': 'application/json' })
  response.end(JSON.stringify(body))
}

async function readJson(request) {
  let body = ''
  for await (const chunk of request) body += chunk
  return JSON.parse(body || '{}')
}

export async function handle(request, response) {
  const url = new URL(request.url, 'http://localhost')
  if (!isAuthorized(request)) {
    return reply(response, 401, { error: 'Missing or wrong API key' })
  }
  if (request.method === 'GET' && url.pathname === '/tasks') {
    return reply(response, 200, { tasks: listTasks() })
  }
  if (request.method === 'POST' && url.pathname === '/tasks') {
    const { title } = await readJson(request)
    return reply(response, 201, createTask(title))
  }
  return reply(response, 404, { error: 'Not found' })
}

export const server = createServer(handle)
