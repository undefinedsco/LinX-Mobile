import React, { useState } from 'react';
import { fireEvent, render, waitFor } from '@testing-library/react-native';
import { GestureHandlerRootView } from 'react-native-gesture-handler';
import {
  createDefaultStructuredViewState,
  type FilesStructuredProjection,
  type StructuredViewStateV1,
} from '../src/linx/files/contract';
import { StructuredKanban, type KanbanMove } from '../src/linx/files/ui/StructuredKanban';
import { StructuredWhiteboard } from '../src/linx/files/ui/StructuredWhiteboard';

const DOCUMENT = 'https://pod.example/alice/private/board.ttl';
const STATUS = 'https://schema.org/status';
const NAME = 'https://schema.org/name';
const projection: FilesStructuredProjection = {
  documentUri: DOCUMENT,
  sourceFormat: 'turtle',
  classScope: null,
  namespaces: { schema: 'https://schema.org/' },
  predicates: [STATUS, NAME],
  warnings: [],
  rows: [
    row('one', 'todo', 'One'),
    row('two', 'done', 'Two'),
  ],
};

function row(fragment: string, status: string, name: string): FilesStructuredProjection['rows'][number] {
  const subject = { termType: 'named-node' as const, value: `${DOCUMENT}#${fragment}` };
  return {
    subject,
    cells: [
      {
        subject,
        predicate: { termType: 'named-node', value: STATUS },
        values: [{
          termType: 'literal',
          value: status,
          datatype: 'http://www.w3.org/2001/XMLSchema#string',
          language: null,
        }],
        valueKind: 'enum',
        pending: false,
      },
      {
        subject,
        predicate: { termType: 'named-node', value: NAME },
        values: [{
          termType: 'literal',
          value: name,
          datatype: 'http://www.w3.org/2001/XMLSchema#string',
          language: null,
        }],
        valueKind: 'scalar',
        pending: false,
      },
    ],
  };
}

function WhiteboardHarness({ capture }: { capture(state: StructuredViewStateV1): void }) {
  const [state, setState] = useState<StructuredViewStateV1>(() => ({
    ...createDefaultStructuredViewState(DOCUMENT),
    viewMode: 'whiteboard' as const,
  }));
  capture(state);
  return (
    <StructuredWhiteboard
      onQuickCreate={jest.fn().mockResolvedValue(undefined)}
      onStageRelation={jest.fn().mockResolvedValue(undefined)}
      onUpdate={update => setState(current => update(current))}
      projection={projection}
      staging={false}
      state={state}
    />
  );
}

test('whiteboard deletion is device-local and undo restores the subject card', async () => {
  let latest!: StructuredViewStateV1;
  const screen = await render(
    <GestureHandlerRootView style={{ flex: 1 }}>
      <WhiteboardHarness capture={state => { latest = state; }} />
    </GestureHandlerRootView>,
  );

  await fireEvent(await screen.findByLabelText('Whiteboard card one'), 'accessibilityTap');
  await fireEvent.press(screen.getByText('Delete'));

  expect(latest.whiteboard.hiddenSubjectUris).toEqual([`${DOCUMENT}#one`]);
  expect(screen.queryByLabelText('Whiteboard card one')).toBeNull();

  await fireEvent.press(screen.getByText('Undo'));
  expect(latest.whiteboard.hiddenSubjectUris).toEqual([]);
  expect(screen.getByLabelText('Whiteboard card one')).toBeTruthy();
});

test('whiteboard distinguishes a local visual relation from a staged predicate relation', async () => {
  let latest!: StructuredViewStateV1;
  const staged = jest.fn().mockResolvedValue(undefined);
  function Harness() {
    const [state, setState] = useState<StructuredViewStateV1>(() => createDefaultStructuredViewState(DOCUMENT));
    latest = state;
    return (
      <StructuredWhiteboard
        onQuickCreate={jest.fn().mockResolvedValue(undefined)}
        onStageRelation={staged}
        onUpdate={update => setState(current => update(current))}
        projection={projection}
        staging={false}
        state={state}
      />
    );
  }
  const screen = await render(
    <GestureHandlerRootView style={{ flex: 1 }}><Harness /></GestureHandlerRootView>,
  );

  await fireEvent.press(screen.getByText('Multi'));
  await fireEvent(await screen.findByLabelText('Whiteboard card one'), 'accessibilityTap');
  await fireEvent(await screen.findByLabelText('Whiteboard card two'), 'accessibilityTap');
  await fireEvent.press(screen.getByText('Link'));
  await fireEvent.press(await screen.findByText('Visual only'));

  expect(latest.whiteboard.relations).toHaveLength(1);
  expect(latest.whiteboard.relations[0].predicate).toBeNull();
  expect(staged).not.toHaveBeenCalled();

  await fireEvent.press(screen.getByText('Link'));
  await fireEvent.changeText(await screen.findByLabelText('Relation predicate URI'), 'https://schema.org/knows');
  await fireEvent.press(screen.getByText('Stage data link'));
  await waitFor(() => expect(staged).toHaveBeenCalledWith({
    fromSubjectUri: `${DOCUMENT}#one`,
    toSubjectUri: `${DOCUMENT}#two`,
    predicate: 'https://schema.org/knows',
  }));
  await waitFor(() => expect(latest.whiteboard.relations.at(-1)?.predicate).toBe('https://schema.org/knows'));
});

test('Kanban accessibility controls stage a cross-lane move and quick create', async () => {
  const move = jest.fn(async (_items: KanbanMove[], _lane: string) => undefined);
  const create = jest.fn(async (_lane: string, _title: string) => undefined);
  function Harness() {
    const [state, setState] = useState<StructuredViewStateV1>(() => ({
      ...createDefaultStructuredViewState(DOCUMENT),
      viewMode: 'kanban' as const,
      kanban: {
        ...createDefaultStructuredViewState(DOCUMENT).kanban,
        groupingPredicate: STATUS,
        laneOrder: ['todo', 'done'],
      },
    }));
    return (
      <StructuredKanban
        onMove={move}
        onQuickCreate={create}
        onUpdate={update => setState(current => update(current))}
        projection={projection}
        staging={false}
        state={state}
      />
    );
  }
  const screen = await render(
    <GestureHandlerRootView style={{ flex: 1 }}><Harness /></GestureHandlerRootView>,
  );

  await fireEvent(await screen.findByLabelText('Kanban card one'), 'accessibilityTap');
  await fireEvent.press(screen.getByText('Selected →'));
  await waitFor(() => expect(move).toHaveBeenCalledWith([
    expect.objectContaining({ row: expect.objectContaining({ subject: expect.objectContaining({ value: `${DOCUMENT}#one` }) }) }),
  ], 'done'));

  await fireEvent.press(screen.getAllByText('＋')[0]);
  await fireEvent.changeText(await screen.findByLabelText('New Kanban card title'), 'New task');
  await fireEvent.press(screen.getByText('Stage proposal'));
  await waitFor(() => expect(create).toHaveBeenCalledWith('todo', 'New task'));
});
