export function sortByDueDate(tasks) {
  return [...tasks].sort((a, b) => (a.dueDate ?? Infinity) - (b.dueDate ?? Infinity))
}
