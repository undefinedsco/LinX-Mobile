import { useCallback, useEffect, useRef, useState } from 'react';
import type {
  FilesRdfTerm,
  FilesStructuredCell,
  StructuredViewStateV1,
} from '../contract';
import type { PodFileEntry } from '../domain';
import type {
  StructuredCellDraft,
  StructuredResourceService,
  StructuredResourceSnapshot,
} from '../data/StructuredResourceService';
import type { StructuredViewStateStore } from '../data/LocalFilesStateStore';

export interface StructuredResourceState {
  snapshot: StructuredResourceSnapshot | null;
  viewState: StructuredViewStateV1 | null;
  loading: boolean;
  staging: boolean;
  errorMessage?: string;
  reload(): Promise<void>;
  updateViewState(
    update: (current: StructuredViewStateV1) => StructuredViewStateV1,
  ): void;
  stageCell(input: {
    subject: FilesRdfTerm;
    cell: FilesStructuredCell;
    nextValues: string[];
    reason?: string;
  }): Promise<void>;
  stageCells(inputs: Array<{
    subject: FilesRdfTerm;
    cell: FilesStructuredCell;
    nextValues: string[];
    reason?: string;
  }>): Promise<void>;
}

export function useStructuredResource(input: {
  entry: PodFileEntry;
  webId: string;
  service: StructuredResourceService;
  viewStateStore: StructuredViewStateStore;
}): StructuredResourceState {
  const [snapshot, setSnapshot] = useState<StructuredResourceSnapshot | null>(null);
  const [viewState, setViewState] = useState<StructuredViewStateV1 | null>(null);
  const [loading, setLoading] = useState(true);
  const [staging, setStaging] = useState(false);
  const [errorMessage, setErrorMessage] = useState<string>();
  const generationRef = useRef(0);
  const abortRef = useRef<AbortController | null>(null);
  const viewStateRef = useRef<StructuredViewStateV1 | null>(null);
  viewStateRef.current = viewState;

  const load = useCallback(async () => {
    generationRef.current += 1;
    const generation = generationRef.current;
    abortRef.current?.abort();
    const controller = new AbortController();
    abortRef.current = controller;
    setLoading(true);
    setErrorMessage(undefined);
    try {
      const stored = await input.viewStateStore.load(input.webId, input.entry.url);
      const loaded = await input.service.load(
        input.entry,
        stored.classScope,
        controller.signal,
      );
      if (controller.signal.aborted || generation !== generationRef.current) return;
      setViewState(stored);
      setSnapshot(loaded);
    } catch (error) {
      if (!controller.signal.aborted && generation === generationRef.current) {
        setErrorMessage(error instanceof Error ? error.message : String(error));
      }
    } finally {
      if (!controller.signal.aborted && generation === generationRef.current) {
        setLoading(false);
      }
    }
  }, [input.entry, input.service, input.viewStateStore, input.webId]);

  useEffect(() => {
    load().catch(() => undefined);
    return () => abortRef.current?.abort();
  }, [load]);

  const updateViewState = useCallback((
    update: (current: StructuredViewStateV1) => StructuredViewStateV1,
  ) => {
    const current = viewStateRef.current;
    if (!current) return;
    const next = update(current);
    viewStateRef.current = next;
    setViewState(next);
    input.viewStateStore.save(input.webId, next).catch(error => {
      setErrorMessage(error instanceof Error ? error.message : String(error));
    });
  }, [input.viewStateStore, input.webId]);

  const stageCells = useCallback(async (values: Array<{
    subject: FilesRdfTerm;
    cell: FilesStructuredCell;
    nextValues: string[];
    reason?: string;
  }>) => {
    if (!snapshot || staging || values.length === 0) return;
    setStaging(true);
    setErrorMessage(undefined);
    const drafts: StructuredCellDraft[] = values.map(value => ({
      subject: value.subject,
      predicate: value.cell.predicate.value,
      previousValues: value.cell.values,
      nextValues: value.nextValues,
      reason: value.reason ?? 'Edit structured cell',
    }));
    try {
      await input.service.stageCellChanges(snapshot, drafts);
      await load();
    } catch (error) {
      setErrorMessage(error instanceof Error ? error.message : String(error));
    } finally {
      setStaging(false);
    }
  }, [input.service, load, snapshot, staging]);

  const stageCell = useCallback((value: {
    subject: FilesRdfTerm;
    cell: FilesStructuredCell;
    nextValues: string[];
    reason?: string;
  }) => stageCells([value]), [stageCells]);

  return {
    snapshot,
    viewState,
    loading,
    staging,
    errorMessage,
    reload: load,
    updateViewState,
    stageCell,
    stageCells,
  };
}
