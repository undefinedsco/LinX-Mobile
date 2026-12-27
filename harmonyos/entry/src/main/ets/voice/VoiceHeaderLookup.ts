/**
 * Case-insensitive lookup helper for HarmonyOS `@kit.NetworkKit` HTTP response
 * header bags without `JSON.stringify` or regex parsing.
 *
 * Kept as a `.ts` module because ArkTS strict mode forbids dynamic property
 * indexing (`arkts-no-props-by-index`) on plain JS header objects returned by
 * `http.HttpResponse.header`.
 */
export function readHeaderCaseInsensitive(header: object | null | undefined, targetKey: string): string {
  if (!header || typeof header !== 'object') {
    return ''
  }
  const normalizedTarget = targetKey.toLowerCase()
  const record = header as Record<string, unknown>
  const keys = Object.keys(record)
  for (let i = 0; i < keys.length; i++) {
    const key = keys[i]
    if (key.toLowerCase() === normalizedTarget) {
      const value = record[key]
      if (typeof value === 'string') {
        return value
      }
      if (Array.isArray(value) && value.length > 0 && typeof value[0] === 'string') {
        return value[0]
      }
    }
  }
  return ''
}
