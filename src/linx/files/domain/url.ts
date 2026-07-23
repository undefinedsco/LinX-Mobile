import { PodFileError } from './errors';

const SUPPORTED_SCHEMES = new Set(['http:', 'https:']);
const HIDDEN_COMPANION_SUFFIXES = ['.meta', '.acl', '.acr'];

export function isUrlWithinPod(candidate: string, podRootUrl: string): boolean {
  if (hasFragment(candidate) || hasUnsafeRawPath(candidate)) {
    return false;
  }

  let candidateUrl: URL;
  let rootUrl: URL;
  try {
    candidateUrl = new URL(candidate);
    rootUrl = new URL(podRootUrl);
  } catch {
    return false;
  }

  if (
    !SUPPORTED_SCHEMES.has(candidateUrl.protocol.toLowerCase()) ||
    candidateUrl.protocol.toLowerCase() !== rootUrl.protocol.toLowerCase() ||
    candidateUrl.origin.toLowerCase() !== rootUrl.origin.toLowerCase() ||
    candidateUrl.username !== '' ||
    candidateUrl.password !== '' ||
    rootUrl.username !== '' ||
    rootUrl.password !== '' ||
    rootUrl.search !== '' ||
    hasFragment(podRootUrl) ||
    hasUnsafeRawPath(podRootUrl)
  ) {
    return false;
  }

  const candidatePath = decodeSafePath(candidateUrl.pathname);
  const rootPath = decodeSafePath(rootUrl.pathname);
  if (candidatePath === null || rootPath === null) {
    return false;
  }

  const normalizedRoot = rootPath === '/' ? '/' : rootPath.replace(/\/+$/u, '');
  return (
    normalizedRoot === '/' ||
    candidatePath === normalizedRoot ||
    candidatePath.startsWith(`${normalizedRoot}/`)
  );
}

export function assertUrlWithinPod(
  candidate: string,
  podRootUrl: string,
): void {
  if (!isUrlWithinPod(candidate, podRootUrl)) {
    throw new PodFileError('outsidePod');
  }
}

export function asContainerUrl(url: string): string {
  const parsed = new URL(url);
  if (parsed.pathname.endsWith('/')) {
    return parsed.toString();
  }
  const suffix = `${parsed.search}${parsed.hash}`;
  const serialized = parsed.toString();
  const prefix =
    suffix === '' ? serialized : serialized.slice(0, -suffix.length);
  return `${prefix}/${suffix}`;
}

export function appendFileName(
  containerUrl: string,
  proposedName: string,
  isContainer: boolean,
): string {
  const name = validateFileName(proposedName);
  const base = asContainerUrl(containerUrl);
  return new URL(
    `${encodeURIComponent(name)}${isContainer ? '/' : ''}`,
    base,
  ).toString();
}

export function validateFileName(proposedName: string): string {
  const name = proposedName.trim();
  if (!isValidFileName(name)) {
    throw new PodFileError('invalidName');
  }
  return name;
}

export function isValidFileName(proposedName: string): boolean {
  const normalized = proposedName.trim();
  if (normalized === '') {
    return false;
  }

  const decoded = repeatedlyDecode(normalized);
  if (decoded === null) {
    return false;
  }

  return (
    decoded !== '' &&
    decoded !== '.' &&
    decoded !== '..' &&
    !isHiddenCompanion(decoded) &&
    !decoded.includes('/') &&
    !decoded.includes('\\') &&
    !decoded.includes('\0') &&
    !containsControlCharacter(decoded)
  );
}

export function fileNameFromUrl(url: string): string {
  const parsed = new URL(url);
  const path = parsed.pathname.replace(/\/+$/u, '');
  const encodedName = path.slice(path.lastIndexOf('/') + 1);
  try {
    return decodeURIComponent(encodedName);
  } catch {
    return encodedName;
  }
}

export function isContainerUrl(url: string): boolean {
  return new URL(url).pathname.endsWith('/');
}

export function isHiddenCompanion(urlOrName: string): boolean {
  let name = urlOrName;
  try {
    name = fileNameFromUrl(urlOrName);
  } catch {
    // The caller may pass a display name instead of a URL.
  }
  const normalized = name.toLowerCase();
  return HIDDEN_COMPANION_SUFFIXES.some(
    suffix => normalized === suffix || normalized.endsWith(suffix),
  );
}

export function isDirectContainerChild(
  candidate: string,
  containerUrl: string,
): boolean {
  let candidateUrl: URL;
  let container: URL;
  try {
    candidateUrl = new URL(candidate);
    container = new URL(asContainerUrl(containerUrl));
  } catch {
    return false;
  }
  if (candidateUrl.origin !== container.origin) {
    return false;
  }

  const containerPath = decodeSafePath(container.pathname);
  const candidatePath = decodeSafePath(candidateUrl.pathname);
  if (
    containerPath === null ||
    candidatePath === null ||
    !candidatePath.startsWith(containerPath)
  ) {
    return false;
  }

  const remainder = candidatePath
    .slice(containerPath.length)
    .replace(/\/$/u, '');
  return remainder.length > 0 && !remainder.includes('/');
}

function hasFragment(value: string): boolean {
  return value.includes('#');
}

function hasUnsafeRawPath(value: string): boolean {
  const schemeIndex = value.indexOf('://');
  if (schemeIndex < 0) {
    return true;
  }
  const authorityEnd = value.indexOf('/', schemeIndex + 3);
  if (authorityEnd < 0) {
    return false;
  }
  const queryIndex = value.indexOf('?', authorityEnd);
  const fragmentIndex = value.indexOf('#', authorityEnd);
  const end = [queryIndex, fragmentIndex]
    .filter(index => index >= 0)
    .reduce((minimum, index) => Math.min(minimum, index), value.length);
  return decodeSafePath(value.slice(authorityEnd, end)) === null;
}

function decodeSafePath(encodedPath: string): string | null {
  const decoded = repeatedlyDecode(encodedPath);
  if (decoded === null || decoded.includes('\\') || decoded.includes('\0')) {
    return null;
  }
  const segments = decoded.split('/');
  if (segments.some(segment => segment === '.' || segment === '..')) {
    return null;
  }
  return decoded.startsWith('/') ? decoded : `/${decoded}`;
}

function repeatedlyDecode(value: string): string | null {
  let decoded = value;
  try {
    for (let round = 0; round < 4; round += 1) {
      const next = decodeURIComponent(decoded);
      if (next === decoded) {
        break;
      }
      decoded = next;
    }
  } catch {
    return null;
  }
  return decoded;
}

function containsControlCharacter(value: string): boolean {
  for (let index = 0; index < value.length; index += 1) {
    const codePoint = value.charCodeAt(index);
    if (codePoint < 32 || codePoint === 127) {
      return true;
    }
  }
  return false;
}
