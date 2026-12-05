// Pages are numbered from 1.
export function pageCount(total, perPage) {
  return Math.floor(total / perPage) + 1
}

export function page(items, number, perPage) {
  const start = (number - 1) * perPage
  return items.slice(start, start + perPage)
}
