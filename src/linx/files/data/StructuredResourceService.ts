import {
  createFilesProposalBase,
  overlayFilesStructuredProposals,
  projectFilesStructuredResource,
  type FilesRdfTerm,
  type FilesStructuredCellProposal,
  type FilesStructuredProjection,
} from '../contract';
import type { PodFileEntry, PodTextDocument } from '../domain';
import type { PodFileRepositoryProviding } from './PodFileRepository';
import type { ProposalService } from './ProposalService';

export interface StructuredResourceSnapshot {
  entry: PodFileEntry;
  document: PodTextDocument;
  canonicalProjection: FilesStructuredProjection;
  projection: FilesStructuredProjection;
  pendingProposals: FilesStructuredCellProposal[];
}

export interface StructuredCellDraft {
  subject: FilesRdfTerm;
  predicate: string;
  previousValues: FilesRdfTerm[];
  nextValues: string[];
  reason: string;
}

export class StructuredResourceService {
  constructor(
    private readonly repository: PodFileRepositoryProviding,
    private readonly proposals: ProposalService,
  ) {}

  async load(
    entry: PodFileEntry,
    classScope: string | null = null,
    signal?: AbortSignal,
  ): Promise<StructuredResourceSnapshot> {
    const [document, allProposals] = await Promise.all([
      this.repository.readText(entry.url, { signal }),
      this.proposals.list(signal),
    ]);
    const pendingProposals = allProposals.filter(
      (proposal): proposal is FilesStructuredCellProposal =>
        proposal.kind === 'structured-cell-change-proposal' &&
        proposal.documentUri === entry.url,
    );
    const canonicalProjection = projectFilesStructuredResource({
      documentUri: entry.url,
      source: document.content,
      mimeType: document.mimeType,
      classScope,
    });
    return {
      entry,
      document,
      canonicalProjection,
      projection: overlayFilesStructuredProposals(
        canonicalProjection,
        pendingProposals,
      ),
      pendingProposals,
    };
  }

  async stageCellChange(
    snapshot: StructuredResourceSnapshot,
    draft: StructuredCellDraft,
    signal?: AbortSignal,
  ): Promise<FilesStructuredCellProposal> {
    const [proposal] = await this.stageCellChanges(snapshot, [draft], signal);
    return proposal;
  }

  /**
   * Stages an ordered, non-atomic group of immutable cell proposals. The first
   * proposal retains the snapshot ETag; later proposals still use write-time
   * If-Match CAS but intentionally omit the original ETag so an in-order batch
   * can advance the canonical Resource between decisions.
   */
  async stageCellChanges(
    snapshot: StructuredResourceSnapshot,
    drafts: readonly StructuredCellDraft[],
    signal?: AbortSignal,
  ): Promise<FilesStructuredCellProposal[]> {
    const createdAt = new Date().toISOString();
    const firstSequence = snapshot.pendingProposals.reduce(
      (largest, proposal) => Math.max(largest, proposal.sequence),
      0,
    ) + 1;
    const staged: FilesStructuredCellProposal[] = [];
    for (const [index, draft] of drafts.entries()) {
      const proposal: FilesStructuredCellProposal = {
        ...createFilesProposalBase({
          podRootUri: this.repository.podRootUrl,
          category: 'cell',
          label: `${shortName(draft.subject.value)}-${shortName(draft.predicate)}`,
          createdAt,
          sequence: firstSequence + index,
          baseEtag: index === 0 ? snapshot.document.etag || null : null,
          identityParts: [
            snapshot.document.url,
            draft.subject.value,
            draft.predicate,
            draft.nextValues,
          ],
        }),
        kind: 'structured-cell-change-proposal',
        operation: 'replace-values',
        documentUri: snapshot.document.url,
        subject: draft.subject.value,
        predicate: draft.predicate,
        previousValues: draft.previousValues.map(termValue),
        nextValues: draft.nextValues,
        reason: draft.reason.trim() || 'Edit structured cell',
      };
      staged.push(await this.proposals.stage(proposal, signal) as FilesStructuredCellProposal);
    }
    return staged;
  }
}

function termValue(term: FilesRdfTerm): string {
  return term.termType === 'named-node' ? term.value : term.value;
}

function shortName(value: string): string {
  const withoutFragment = value.split('#').at(-1) ?? value;
  return withoutFragment.split('/').filter(Boolean).at(-1) ?? 'value';
}
