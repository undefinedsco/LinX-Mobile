import type { PodFileEntry } from './types';

export const MAX_EDITABLE_TEXT_BYTES = 5 * 1024 * 1024;

export type PodFileContentKind =
  | 'folder'
  | 'text'
  | 'markdown'
  | 'json'
  | 'rdf'
  | 'image'
  | 'pdf'
  | 'other';

const RDF_EXTENSIONS = new Set(['ttl', 'rdf', 'jsonld']);
const TEXT_EXTENSIONS = new Set([
  'txt',
  'csv',
  'log',
  'xml',
  'yaml',
  'yml',
  'html',
  'css',
  'js',
  'ts',
  'swift',
]);
const IMAGE_EXTENSIONS = new Set([
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'heic',
  'tif',
  'tiff',
  'svg',
]);

export function classifyFileContent(input: {
  url: string;
  mimeType?: string;
  isContainer?: boolean;
}): PodFileContentKind {
  if (input.isContainer === true) {
    return 'folder';
  }

  const mimeType = normalizeMimeType(input.mimeType);
  if (
    mimeType === 'text/turtle' ||
    mimeType === 'application/ld+json' ||
    mimeType === 'application/rdf+xml'
  ) {
    return 'rdf';
  }

  const extension = fileExtension(input.url);
  if (RDF_EXTENSIONS.has(extension)) {
    return 'rdf';
  }
  if (extension === 'md' || extension === 'markdown') {
    return 'markdown';
  }
  if (extension === 'json') {
    return 'json';
  }
  if (extension === 'pdf') {
    return 'pdf';
  }
  if (IMAGE_EXTENSIONS.has(extension)) {
    return 'image';
  }

  if (mimeType === 'application/json') {
    return 'json';
  }
  if (mimeType === 'text/markdown') {
    return 'markdown';
  }
  if (mimeType.startsWith('text/')) {
    return 'text';
  }
  if (mimeType.startsWith('image/')) {
    return 'image';
  }
  if (mimeType === 'application/pdf') {
    return 'pdf';
  }
  if (TEXT_EXTENSIONS.has(extension)) {
    return 'text';
  }
  return 'other';
}

export function isEditableContent(input: {
  url: string;
  mimeType?: string;
  byteCount?: number;
  isContainer?: boolean;
}): boolean {
  const kind = classifyFileContent(input);
  return (
    (kind === 'text' || kind === 'markdown' || kind === 'json') &&
    (input.byteCount === undefined ||
      input.byteCount <= MAX_EDITABLE_TEXT_BYTES)
  );
}

export function isContainerEntry(entry: PodFileEntry): boolean {
  return entry.kind === 'container';
}

export function contentKindForEntry(entry: PodFileEntry): PodFileContentKind {
  return classifyFileContent({
    url: entry.url,
    mimeType: entry.metadata?.mimeType,
    isContainer: isContainerEntry(entry),
  });
}

export function mimeTypeForFileName(name: string): string {
  switch (fileExtension(name)) {
    case 'md':
    case 'markdown':
      return 'text/markdown';
    case 'json':
      return 'application/json';
    case 'jsonld':
      return 'application/ld+json';
    case 'ttl':
      return 'text/turtle';
    case 'rdf':
      return 'application/rdf+xml';
    case 'txt':
    case 'log':
      return 'text/plain';
    case 'csv':
      return 'text/csv';
    case 'html':
      return 'text/html';
    case 'xml':
      return 'application/xml';
    case 'pdf':
      return 'application/pdf';
    case 'png':
      return 'image/png';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'svg':
      return 'image/svg+xml';
    default:
      return 'application/octet-stream';
  }
}

function normalizeMimeType(mimeType?: string): string {
  return (mimeType ?? '').split(';', 1)[0].trim().toLowerCase();
}

function fileExtension(urlOrName: string): string {
  let path = urlOrName;
  try {
    path = new URL(urlOrName).pathname;
  } catch {
    // A display name is also accepted.
  }
  const name = path.slice(path.lastIndexOf('/') + 1);
  const dot = name.lastIndexOf('.');
  return dot >= 0 ? name.slice(dot + 1).toLowerCase() : '';
}
