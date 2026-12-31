// Every API request must send the key from API_KEY in the x-api-key header.
export function isAuthorized(request) {
  const expected = process.env.API_KEY
  return Boolean(expected) && request.headers['x-api-key'] === expected
}
