import type {
  PodFileEntry,
  PodTextDocument,
  TransferProgress,
} from '../domain/types';
import {
  contentKindForEntry,
  isContainerEntry as domainIsContainerEntry,
} from '../domain';
import { filesCopy } from '../copy';

export function isContainerEntry(entry: PodFileEntry): boolean {
  return domainIsContainerEntry(entry);
}

export function displayNameForContainer(url: string, root?: string | null): string {
  if (root && url === root) {
    return filesCopy.rootFolder;
  }
  try {
    const pathname = new URL(url).pathname.replace(/\/+$/, '');
    const value = pathname.split('/').pop();
    return value ? decodeURIComponent(value) : filesCopy.rootFolder;
  } catch {
    return filesCopy.folder;
  }
}

export function fileTypeLabel(entry: PodFileEntry): string {
  if (isContainerEntry(entry)) {
    return filesCopy.folder;
  }
  const mime = entry.metadata?.mimeType?.split(';')[0]?.trim();
  if (mime) {
    const aliases: Record<string, string> = {
      'text/markdown': filesCopy.typeMarkdown,
      'text/plain': filesCopy.typeText,
      'application/json': filesCopy.typeJSON,
      'application/ld+json': filesCopy.typeJSONLD,
      'text/turtle': filesCopy.typeTurtle,
      'application/pdf': filesCopy.typePDF,
    };
    if (aliases[mime]) {
      return aliases[mime];
    }
    if (mime.startsWith('image/')) {
      return filesCopy.typeImage;
    }
    if (mime.startsWith('audio/')) {
      return filesCopy.typeAudio;
    }
    if (mime.startsWith('video/')) {
      return filesCopy.typeVideo;
    }
  }

  const extension = entry.name.split('.').pop();
  return extension && extension !== entry.name
    ? extension.toLocaleUpperCase()
    : filesCopy.file;
}

export function fileKindMark(entry: PodFileEntry): string {
  if (isContainerEntry(entry)) {
    return filesCopy.folderMark;
  }
  const extension = entry.name.split('.').pop();
  return extension && extension !== entry.name
    ? extension.slice(0, 4).toLocaleUpperCase()
    : filesCopy.fileMark;
}

export function formatFileSize(size?: number): string | undefined {
  if (size == null || !Number.isFinite(size) || size < 0) {
    return undefined;
  }
  const units = filesCopy.sizeUnits;
  let value = size;
  let unit = 0;
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1000;
    unit += 1;
  }
  const precision = unit === 0 || value >= 10 ? 0 : 1;
  return `${value.toFixed(precision)} ${units[unit]}`;
}

export function entrySize(entry: PodFileEntry): number | undefined {
  return entry.metadata?.byteCount;
}

export function entryModifiedAt(entry: PodFileEntry): Date | undefined {
  return entry.metadata?.modifiedAt;
}

export function formatModifiedAt(value?: Date): string | undefined {
  if (!value) {
    return undefined;
  }
  if (Number.isNaN(value.getTime())) {
    return undefined;
  }
  return new Intl.DateTimeFormat(undefined, {
    dateStyle: 'medium',
    timeStyle: 'short',
  }).format(value);
}

export function isTextEntry(entry: PodFileEntry): boolean {
  return ['text', 'markdown', 'json', 'rdf'].includes(
    contentKindForEntry(entry),
  );
}

export function isReadOnlyRdfEntry(entry: PodFileEntry): boolean {
  return contentKindForEntry(entry) === 'rdf';
}

export function documentContents(document: PodTextDocument): string {
  return document.content;
}

export function documentIsReadOnly(document: PodTextDocument): boolean {
  return document.readOnly;
}

export function transferProgressValues(progress: TransferProgress | null): {
  total: number;
  completed: number;
  succeeded: number;
  failed: number;
  transferredBytes?: number;
  totalBytes?: number;
} | null {
  if (!progress) {
    return null;
  }
  return {
    total: progress.totalCount,
    completed: progress.completedCount,
    succeeded: progress.succeededCount,
    failed: progress.failures.length,
    transferredBytes: progress.transferredBytes,
    totalBytes: progress.totalBytes,
  };
}
