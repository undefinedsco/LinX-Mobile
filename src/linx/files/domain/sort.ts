import { contentKindForEntry, isContainerEntry } from './content';
import type { FilesSort, PodFileEntry } from './types';

export function sortPodFileEntries(
  entries: readonly PodFileEntry[],
  sort: FilesSort,
): PodFileEntry[] {
  return entries
    .map((entry, index) => ({ entry, index }))
    .sort((left, right) => {
      const leftContainer = isContainerEntry(left.entry);
      const rightContainer = isContainerEntry(right.entry);
      if (leftContainer !== rightContainer) {
        return leftContainer ? -1 : 1;
      }

      const missingComparison = compareMissingValues(
        left.entry,
        right.entry,
        sort,
      );
      if (missingComparison !== 0) {
        return missingComparison;
      }
      const comparison = compareByField(left.entry, right.entry, sort);
      if (comparison === 0) {
        return left.index - right.index;
      }
      return sort.direction === 'ascending' ? comparison : -comparison;
    })
    .map(item => item.entry);
}

function compareMissingValues(
  left: PodFileEntry,
  right: PodFileEntry,
  sort: FilesSort,
): number {
  const values =
    sort.field === 'size'
      ? [left.metadata?.byteCount, right.metadata?.byteCount]
      : sort.field === 'modifiedAt'
      ? [left.metadata?.modifiedAt, right.metadata?.modifiedAt]
      : undefined;
  if (!values || (values[0] === undefined) === (values[1] === undefined)) {
    return 0;
  }
  return values[0] === undefined ? 1 : -1;
}

function compareByField(
  left: PodFileEntry,
  right: PodFileEntry,
  sort: FilesSort,
): number {
  switch (sort.field) {
    case 'name':
      return compareText(left.name, right.name);
    case 'type': {
      const kindComparison = compareText(
        contentKindForEntry(left),
        contentKindForEntry(right),
      );
      return kindComparison || compareText(left.name, right.name);
    }
    case 'size':
      return compareOptionalNumber(
        left.metadata?.byteCount,
        right.metadata?.byteCount,
      );
    case 'modifiedAt':
      return compareOptionalNumber(
        left.metadata?.modifiedAt?.getTime(),
        right.metadata?.modifiedAt?.getTime(),
      );
  }
}

function compareText(left: string, right: string): number {
  return left.localeCompare(right, undefined, {
    numeric: true,
    sensitivity: 'base',
  });
}

function compareOptionalNumber(
  left: number | undefined,
  right: number | undefined,
): number {
  if (left === undefined && right === undefined) {
    return 0;
  }
  if (left === undefined) {
    return 1;
  }
  if (right === undefined) {
    return -1;
  }
  return left === right ? 0 : left < right ? -1 : 1;
}
