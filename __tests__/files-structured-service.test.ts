import type { FilesStructuredCellProposal } from '../src/linx/files/contract';
import {
  StructuredResourceService,
  type StructuredCellDraft,
  type StructuredResourceSnapshot,
} from '../src/linx/files/data/StructuredResourceService';
import type { PodFileRepositoryProviding } from '../src/linx/files/data/PodFileRepository';
import type { ProposalService } from '../src/linx/files/data/ProposalService';

const ROOT = 'https://pod.example/alice/';
const DOCUMENT = `${ROOT}private/board.ttl`;

function snapshot(): StructuredResourceSnapshot {
  return {
    entry: { id: DOCUMENT, url: DOCUMENT, name: 'board.ttl', kind: 'resource' },
    document: {
      url: DOCUMENT,
      content: '<#one> <https://schema.org/status> "todo" .',
      mimeType: 'text/turtle',
      etag: '"v1"',
      byteCount: 52,
      readOnly: false,
    },
    canonicalProjection: {
      documentUri: DOCUMENT,
      sourceFormat: 'turtle',
      classScope: null,
      namespaces: {},
      predicates: [],
      rows: [],
      warnings: [],
    },
    projection: {
      documentUri: DOCUMENT,
      sourceFormat: 'turtle',
      classScope: null,
      namespaces: {},
      predicates: [],
      rows: [],
      warnings: [],
    },
    pendingProposals: [],
  };
}

function drafts(): StructuredCellDraft[] {
  return ['one', 'two'].map(subject => ({
    subject: { termType: 'named-node', value: `${DOCUMENT}#${subject}` },
    predicate: 'https://schema.org/status',
    previousValues: [{
      termType: 'literal',
      value: 'todo',
      datatype: 'http://www.w3.org/2001/XMLSchema#string',
      language: null,
    }],
    nextValues: ['done'],
    reason: 'Move selected cards',
  }));
}

test('stages ordered non-atomic cell proposals with CAS on the batch head', async () => {
  const stage = jest.fn(async (proposal: FilesStructuredCellProposal) => proposal);
  const service = new StructuredResourceService(
    { podRootUrl: ROOT } as PodFileRepositoryProviding,
    { stage } as unknown as ProposalService,
  );

  const result = await service.stageCellChanges(snapshot(), drafts());

  expect(result.map(proposal => proposal.sequence)).toEqual([1, 2]);
  expect(result.map(proposal => proposal.baseEtag)).toEqual(['"v1"', null]);
  expect(result.every(proposal => proposal.appliesAtomically === false)).toBe(true);
  expect(stage).toHaveBeenCalledTimes(2);
  expect(stage.mock.calls[0][0].subject).toBe(`${DOCUMENT}#one`);
  expect(stage.mock.calls[1][0].subject).toBe(`${DOCUMENT}#two`);
});

test('does not roll back an immutable proposal when a later batch stage fails', async () => {
  const stage = jest.fn()
    .mockImplementationOnce(async (proposal: FilesStructuredCellProposal) => proposal)
    .mockRejectedValueOnce(new Error('second write failed'));
  const service = new StructuredResourceService(
    { podRootUrl: ROOT } as PodFileRepositoryProviding,
    { stage } as unknown as ProposalService,
  );

  await expect(service.stageCellChanges(snapshot(), drafts())).rejects.toThrow('second write failed');
  expect(stage).toHaveBeenCalledTimes(2);
});
