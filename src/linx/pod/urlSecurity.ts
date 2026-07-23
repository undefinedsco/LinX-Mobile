const ENCODED_TRAVERSAL = /%(?:25)*(?:2e|2f|5c)/i;

function hasUnsafeRawPath(value: string): boolean {
  const schemeIndex = value.indexOf('://');
  if (schemeIndex < 0) {
    return true;
  }
  const pathStart = value.indexOf('/', schemeIndex + 3);
  if (pathStart < 0) {
    return false;
  }
  const queryStart = value.indexOf('?', pathStart);
  const fragmentStart = value.indexOf('#', pathStart);
  const pathEnd = [queryStart, fragmentStart]
    .filter(index => index >= 0)
    .reduce((minimum, index) => Math.min(minimum, index), value.length);
  const rawPath = value.slice(pathStart, pathEnd);
  return (
    rawPath.includes('\\') ||
    rawPath.includes('\0') ||
    rawPath.split('/').some(segment => segment === '.' || segment === '..')
  );
}

function normalizedPort(url: URL): string {
  if (url.port) {
    return url.port;
  }

  return url.protocol === 'https:'
    ? '443'
    : url.protocol === 'http:'
      ? '80'
      : '';
}

function normalizedRootPath(pathname: string): string {
  const path = pathname || '/';
  return path.endsWith('/') ? path : `${path}/`;
}

/**
 * Validates an authenticated Pod URL before a bearer token is requested.
 * Native file transfers repeat the same checks as defense in depth.
 */
export function assertPodScopedUrl(candidate: string, podRoot: string): void {
  if (ENCODED_TRAVERSAL.test(candidate) || ENCODED_TRAVERSAL.test(podRoot)) {
    throw new Error('Pod URL contains encoded traversal characters.');
  }
  if (hasUnsafeRawPath(candidate) || hasUnsafeRawPath(podRoot)) {
    throw new Error('Pod URL contains unsafe traversal characters.');
  }

  let target: URL;
  let root: URL;
  try {
    target = new URL(candidate);
    root = new URL(podRoot);
  } catch {
    throw new Error('Pod URL is invalid.');
  }

  if (
    (target.protocol !== 'https:' && target.protocol !== 'http:') ||
    target.protocol !== root.protocol ||
    target.hostname.toLowerCase() !== root.hostname.toLowerCase() ||
    normalizedPort(target) !== normalizedPort(root)
  ) {
    throw new Error('Pod URL must have the same origin as the Pod root.');
  }

  if (
    target.username ||
    target.password ||
    target.hash ||
    root.username ||
    root.password ||
    root.hash ||
    root.search
  ) {
    throw new Error(
      'Pod URL must not contain user information, a fragment, or a root query.',
    );
  }

  let targetPath: string;
  let rootPath: string;
  try {
    targetPath = decodeURIComponent(target.pathname);
    rootPath = decodeURIComponent(root.pathname);
  } catch {
    throw new Error('Pod URL contains invalid percent encoding.');
  }

  if (targetPath.includes('\\') || rootPath.includes('\\')) {
    throw new Error('Pod URL contains an invalid path separator.');
  }

  const rootContainerPath = normalizedRootPath(rootPath);
  if (
    targetPath !== rootPath &&
    targetPath !== rootContainerPath.slice(0, -1) &&
    !targetPath.startsWith(rootContainerPath)
  ) {
    throw new Error('Pod URL is outside the authenticated Pod root.');
  }
}
