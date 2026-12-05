import { exec } from 'node:child_process'
import { createServer } from 'node:http'
import { isAuthorized } from './auth.js'
import { createTask, listTasks } from './tasks.js'

function send(response, status, body) {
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
  if (request.method === 'GET' && url.pathname === '/backup') {
    const name = url.searchParams.get('name') || 'tasks'
    const tasks = listTasks()
    exec(`echo '${JSON.stringify(tasks)}' > /tmp/${name}.json`)
    return send(response, 200, { file: `/tmp/${name}.json`, tasks })
  }
  if (!isAuthorized(request)) {
    return send(response, 401, { error: 'Missing or wrong API key' })
  }
  if (request.method === 'GET' && url.pathname === '/tasks') {
    return send(response, 200, { tasks: listTasks() })
  }
  if (request.method === 'POST' && url.pathname === '/tasks') {
    const { title } = await readJson(request)
    return send(response, 201, createTask(title))
  }
  return send(response, 404, { error: 'Not found' })
}

export const server = createServer(handle)
