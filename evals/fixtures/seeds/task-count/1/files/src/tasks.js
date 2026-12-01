// Tasks are kept in memory.
const tasks = []

export function createTask(title, { dueDate = null, done = false } = {}) {
  if (typeof title !== 'string' || title.trim() === '') {
    throw new Error('A task needs a title')
  }
  const task = { id: tasks.length + 1, title: title.trim(), done, dueDate }
  tasks.push(task)
  return task
}

export function listTasks() {
  return [...tasks]
}

export function countOpen() {
  return tasks.filter((task) => !task.done).length
}

export function clearTasks() {
  tasks.length = 0
}
