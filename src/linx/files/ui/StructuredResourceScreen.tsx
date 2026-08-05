import React, { useMemo, useState } from 'react';
import {
  ActivityIndicator,
  FlatList,
  Modal,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  useColorScheme,
  View,
} from 'react-native';
import type {
  FilesRdfTerm,
  FilesStructuredCell,
  FilesStructuredProjection,
  FilesStructuredRow,
  StructuredViewStateV1,
} from '../contract';
import type { PodFileEntry } from '../domain';
import type { StructuredResourceService } from '../data/StructuredResourceService';
import type { StructuredViewStateStore } from '../data/LocalFilesStateStore';
import { useStructuredResource } from '../state';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';
import { StructuredKanban } from './StructuredKanban';
import { StructuredWhiteboard } from './StructuredWhiteboard';

type EditableCell = { row: FilesStructuredRow; cell: FilesStructuredCell };
type UpdateState = (update: (value: StructuredViewStateV1) => StructuredViewStateV1) => void;

export function StructuredResourceScreen({
  entry,
  webId,
  service,
  viewStateStore,
  onBack,
}: {
  entry: PodFileEntry;
  webId: string;
  service: StructuredResourceService;
  viewStateStore: StructuredViewStateStore;
  onBack(): void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const state = useStructuredResource({ entry, webId, service, viewStateStore });
  const [editing, setEditing] = useState<EditableCell | null>(null);
  const setMode = (viewMode: StructuredViewStateV1['viewMode']) => state.updateViewState(current => ({
    ...current,
    viewMode,
    openViews: viewMode === 'table'
      ? current.openViews
      : Array.from(new Set([...current.openViews, viewMode])),
  }));

  return (
    <View style={[styles.screen, { backgroundColor: colors.background }]}>
      <View style={[styles.header, { borderBottomColor: colors.border }]}>
        <HeaderAction label="Back" onPress={onBack} />
        <View style={styles.titleWrap}>
          <Text numberOfLines={1} style={[styles.title, { color: colors.text }]}>{entry.name}</Text>
          <Text style={[styles.subtitle, { color: colors.secondaryText }]}>Structured Resource</Text>
        </View>
        <HeaderAction label="Reload" onPress={() => state.reload().catch(() => undefined)} />
      </View>
      {state.errorMessage ? <Text accessibilityRole="alert" style={[styles.error, { color: colors.text }]}>{state.errorMessage}</Text> : null}
      <View style={[styles.modeBar, { borderBottomColor: colors.border }]}>
        {(['table', 'kanban', 'whiteboard', 'raw'] as const).map(mode => (
          <Pressable
            accessibilityRole="button"
            accessibilityState={{ selected: state.viewState?.viewMode === mode }}
            key={mode}
            onPress={() => setMode(mode)}
            style={[styles.mode, state.viewState?.viewMode === mode && styles.selected]}>
            <Text style={[{ color: colors.text }, state.viewState?.viewMode === mode && styles.selectedText]}>{titleCase(mode)}</Text>
          </Pressable>
        ))}
      </View>
      {state.loading && !state.snapshot ? (
        <Centered><ActivityIndicator color={LinxPalette.accent} /></Centered>
      ) : state.snapshot && state.viewState ? (
        <>
          {state.snapshot.projection.warnings.map(warning => (
            <Text key={warning} style={[styles.warning, { color: colors.secondaryText }]}>{warning}</Text>
          ))}
          {state.viewState.viewMode === 'table' ? (
            <StructuredTable projection={state.snapshot.projection} state={state.viewState} onEdit={setEditing} onUpdate={state.updateViewState} />
          ) : state.viewState.viewMode === 'kanban' ? (
            <StructuredKanban
              onQuickCreate={(lane, title) => {
                const projection = state.snapshot!.projection;
                const grouping = state.viewState!.kanban.groupingPredicate ?? projection.predicates[0];
                if (!grouping) return Promise.resolve();
                const labelPredicate = projection.predicates.find(predicate => (
                  predicate !== grouping && /(?:name|label|title)$/i.test(predicate)
                )) ?? 'http://www.w3.org/2000/01/rdf-schema#label';
                const subject: FilesRdfTerm = {
                  termType: 'named-node',
                  value: `${entry.url.split('#')[0]}#${slug(title)}-${Date.now().toString(36)}`,
                };
                return state.stageCells([
                  {
                    subject,
                    cell: emptyCell(subject, labelPredicate),
                    nextValues: [title],
                    reason: 'Quick create Kanban subject',
                  },
                  {
                    subject,
                    cell: emptyCell(subject, grouping),
                    nextValues: [lane],
                    reason: 'Place new subject in Kanban lane',
                  },
                ]);
              }}
              projection={state.snapshot.projection}
              state={state.viewState}
              staging={state.staging}
              onMove={(items, lane) => state.stageCells(items.map(({ row, cell }) => ({
                subject: row.subject,
                cell,
                nextValues: [lane],
                reason: 'Move Kanban card',
              })))}
              onUpdate={state.updateViewState}
            />
          ) : state.viewState.viewMode === 'whiteboard' ? (
            <StructuredWhiteboard
              onQuickCreate={title => {
                const projection = state.snapshot!.projection;
                const labelPredicate = projection.predicates.find(predicate => /(?:name|label|title)$/i.test(predicate))
                  ?? 'http://www.w3.org/2000/01/rdf-schema#label';
                const subject: FilesRdfTerm = {
                  termType: 'named-node',
                  value: `${entry.url.split('#')[0]}#${slug(title)}-${Date.now().toString(36)}`,
                };
                return state.stageCell({
                  subject,
                  cell: emptyCell(subject, labelPredicate),
                  nextValues: [title],
                  reason: 'Quick create Whiteboard subject',
                });
              }}
              onStageRelation={({ fromSubjectUri, toSubjectUri, predicate }) => {
                const row = state.snapshot!.projection.rows.find(value => value.subject.value === fromSubjectUri);
                const subject: FilesRdfTerm = row?.subject ?? { termType: 'named-node', value: fromSubjectUri };
                const cell = row ? cellFor(row, predicate) ?? emptyCell(subject, predicate) : emptyCell(subject, predicate);
                return state.stageCell({
                  subject,
                  cell,
                  nextValues: Array.from(new Set([...cell.values.map(value => value.value), toSubjectUri])),
                  reason: 'Connect Whiteboard subjects',
                });
              }}
              onUpdate={state.updateViewState}
              projection={state.snapshot.projection}
              staging={state.staging}
              state={state.viewState}
            />
          ) : (
            <ScrollView contentContainerStyle={styles.rawWrap}>
              <Text selectable style={[styles.raw, { color: colors.text }]}>{state.snapshot.document.content}</Text>
            </ScrollView>
          )}
        </>
      ) : (
        <Centered><Text style={{ color: colors.secondaryText }}>Unable to load this Resource.</Text></Centered>
      )}
      <CellEditor
        value={editing}
        saving={state.staging}
        onCancel={() => setEditing(null)}
        onSave={values => {
          if (!editing) return;
          state.stageCell({ subject: editing.row.subject, cell: editing.cell, nextValues: values })
            .then(() => setEditing(null))
            .catch(() => undefined);
        }}
      />
    </View>
  );
}

function StructuredTable({ projection, state, onEdit, onUpdate }: {
  projection: FilesStructuredProjection;
  state: StructuredViewStateV1;
  onEdit(value: EditableCell): void;
  onUpdate: UpdateState;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const predicates = projection.predicates.filter(value => !state.hiddenPredicates.includes(value));
  const rows = useMemo(() => {
    const query = state.searchText.trim().toLowerCase();
    const filtered = query ? projection.rows.filter(row => row.subject.value.toLowerCase().includes(query)
      || row.cells.some(cell => cell.values.some(value => value.value.toLowerCase().includes(query)))) : projection.rows;
    if (!state.sortKey) return filtered;
    return [...filtered].sort((left, right) => {
      const a = cellFor(left, state.sortKey!)?.values[0]?.value ?? '';
      const b = cellFor(right, state.sortKey!)?.values[0]?.value ?? '';
      return a.localeCompare(b, undefined, { numeric: true }) * (state.sortDirection === 'asc' ? 1 : -1);
    });
  }, [projection.rows, state.searchText, state.sortDirection, state.sortKey]);
  return (
    <View style={styles.flex}>
      <View style={styles.tools}>
        <TextInput
          accessibilityLabel="Search structured rows"
          onChangeText={searchText => onUpdate(current => ({ ...current, searchText }))}
          placeholder="Search rows"
          placeholderTextColor={colors.secondaryText}
          style={[styles.search, { borderColor: colors.border, color: colors.text }]}
          value={state.searchText}
        />
        <Pressable
          accessibilityRole="button"
          onPress={() => onUpdate(current => ({ ...current, hiddenPredicates: [] }))}
          style={styles.toolAction}>
          <Text style={styles.action}>Show all</Text>
        </Pressable>
      </View>
      <ScrollView horizontal style={styles.flex}>
        <View>
          <View style={[styles.row, { borderColor: colors.border }]}>
            <Text style={[styles.subject, styles.heading, { color: colors.text }]}>Subject</Text>
            {predicates.map(predicate => (
              <View key={predicate} style={styles.cell}>
                <Pressable accessibilityRole="button" onPress={() => onUpdate(current => ({
                  ...current,
                  sortKey: predicate,
                  sortDirection: current.sortKey === predicate && current.sortDirection === 'asc' ? 'desc' : 'asc',
                }))}>
                  <Text numberOfLines={2} style={[styles.heading, { color: colors.text }]}>
                    {compact(predicate)}{state.sortKey === predicate ? (state.sortDirection === 'asc' ? ' ↑' : ' ↓') : ''}
                  </Text>
                </Pressable>
                <Pressable accessibilityLabel={`Hide ${compact(predicate)} column`} onPress={() => onUpdate(current => ({
                  ...current,
                  hiddenPredicates: [...current.hiddenPredicates, predicate],
                }))}>
                  <Text style={[styles.tiny, { color: colors.secondaryText }]}>hide</Text>
                </Pressable>
              </View>
            ))}
          </View>
          <FlatList
            data={rows}
            initialNumToRender={20}
            keyExtractor={row => `${row.subject.termType}:${row.subject.value}`}
            removeClippedSubviews
            renderItem={({ item: row }) => (
              <View style={[styles.row, { borderColor: colors.border }]}>
                <Text numberOfLines={2} selectable style={[styles.subject, { color: colors.text }]}>{compact(row.subject.value)}</Text>
                {predicates.map(predicate => {
                  const cell = cellFor(row, predicate) ?? emptyCell(row.subject, predicate);
                  return (
                    <Pressable
                      accessibilityLabel={`Edit ${compact(predicate)} for ${compact(row.subject.value)}`}
                      accessibilityRole="button"
                      key={predicate}
                      onPress={() => onEdit({ row, cell })}
                      style={[styles.cell, cell.pending && styles.pending]}>
                      <Text numberOfLines={3} style={{ color: colors.text }}>{displayValues(cell)}{cell.pending ? ' *' : ''}</Text>
                      <Text style={[styles.tiny, { color: colors.secondaryText }]}>{cell.valueKind}</Text>
                    </Pressable>
                  );
                })}
              </View>
            )}
          />
        </View>
      </ScrollView>
    </View>
  );
}

function CellEditor({ value, saving, onCancel, onSave }: {
  value: EditableCell | null;
  saving: boolean;
  onCancel(): void;
  onSave(values: string[]): void;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const [draft, setDraft] = useState('');
  const [error, setError] = useState<string>();
  React.useEffect(() => {
    setDraft(value?.cell.values.map(term => term.value).join(', ') ?? '');
    setError(undefined);
  }, [value]);
  const submit = () => {
    if (!value) return;
    const values = draft.split(',').map(item => item.trim()).filter(Boolean);
    const validation = validate(value.cell, values);
    if (validation) return setError(validation);
    onSave(values);
  };
  return (
    <Modal animationType="slide" onRequestClose={onCancel} transparent visible={value !== null}>
      <View style={styles.backdrop}>
        <View style={[styles.sheet, { backgroundColor: colors.backgroundAlt }]}>
          <Text style={[styles.sheetTitle, { color: colors.text }]}>Edit {value ? compact(value.cell.predicate.value) : ''}</Text>
          <Text style={{ color: colors.secondaryText }}>Type: {value?.cell.valueKind ?? 'scalar'} · comma-separated values</Text>
          <TextInput multiline onChangeText={setDraft} style={[styles.input, { borderColor: colors.border, color: colors.text }]} value={draft} />
          {error ? <Text accessibilityRole="alert" style={styles.validation}>{error}</Text> : null}
          <View style={styles.sheetActions}>
            <HeaderAction label="Cancel" onPress={onCancel} />
            {saving ? <ActivityIndicator color={LinxPalette.accent} /> : <HeaderAction label="Stage proposal" onPress={submit} />}
          </View>
        </View>
      </View>
    </Modal>
  );
}

function HeaderAction({ label, onPress }: { label: string; onPress(): void }) {
  return <Pressable accessibilityRole="button" onPress={onPress} style={styles.headerAction}><Text style={styles.action}>{label}</Text></Pressable>;
}
function Centered({ children }: React.PropsWithChildren) { return <View style={styles.center}>{children}</View>; }
function cellFor(row: FilesStructuredRow, predicate: string) { return row.cells.find(cell => cell.predicate.value === predicate); }
function displayValues(cell: FilesStructuredCell) { return cell.values.map(value => value.value).join(', ') || '—'; }
function emptyCell(subject: FilesRdfTerm, predicate: string): FilesStructuredCell {
  return { subject, predicate: { termType: 'named-node', value: predicate }, values: [], valueKind: 'scalar', pending: false };
}
function compact(value: string) { const pieces = value.split(/[/#]/).filter(Boolean); return pieces.at(-1) ?? value; }
function titleCase(value: string) { return value[0].toUpperCase() + value.slice(1); }
function slug(value: string) {
  return value.trim().toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 48) || 'subject';
}
function validate(cell: FilesStructuredCell, values: string[]) {
  if (cell.valueKind === 'number' && values.some(value => !Number.isFinite(Number(value)))) return 'Enter valid numbers.';
  if (cell.valueKind === 'boolean' && values.some(value => !['true', 'false'].includes(value))) return 'Boolean values must be true or false.';
  if (cell.valueKind === 'date' && values.some(value => Number.isNaN(Date.parse(value)))) return 'Enter valid ISO dates.';
  if (cell.valueKind === 'relation' && values.some(value => !/^https?:\/\//i.test(value))) return 'Relations must be absolute HTTP(S) URIs.';
  return undefined;
}

const styles = StyleSheet.create({
  screen: { flex: 1 }, flex: { flex: 1 }, center: { alignItems: 'center', flex: 1, justifyContent: 'center', padding: 24 },
  header: { alignItems: 'center', borderBottomWidth: StyleSheet.hairlineWidth, flexDirection: 'row', minHeight: 58, paddingHorizontal: 6 },
  headerAction: { alignItems: 'center', justifyContent: 'center', minHeight: 44, minWidth: 64 },
  titleWrap: { alignItems: 'center', flex: 1 }, title: { fontSize: 16, fontWeight: '800', maxWidth: 220 }, subtitle: { fontSize: 11 },
  action: { color: LinxPalette.accent, fontWeight: '700' }, error: { backgroundColor: 'rgba(238,179,35,.14)', padding: 10 }, warning: { paddingHorizontal: 12, paddingTop: 8 },
  modeBar: { borderBottomWidth: StyleSheet.hairlineWidth, flexDirection: 'row', gap: 5, padding: 8 }, mode: { alignItems: 'center', borderRadius: 8, flex: 1, paddingVertical: 8 }, selected: { backgroundColor: LinxPalette.accent },
  selectedText: { color: '#fff' },
  tools: { flexDirection: 'row', gap: 8, padding: 10 }, search: { borderRadius: 8, borderWidth: StyleSheet.hairlineWidth, flex: 1, minHeight: 40, paddingHorizontal: 10 }, toolAction: { justifyContent: 'center' },
  row: { borderBottomWidth: StyleSheet.hairlineWidth, flexDirection: 'row', minHeight: 66 }, subject: { fontWeight: '600', padding: 10, width: 174 }, cell: { justifyContent: 'center', padding: 10, width: 178 }, heading: { fontWeight: '800' }, tiny: { fontSize: 10, marginTop: 4 }, pending: { backgroundColor: 'rgba(238,179,35,.14)' },
  rawWrap: { padding: 16 }, raw: { fontFamily: 'monospace', fontSize: 13, lineHeight: 20 },
  backdrop: { backgroundColor: 'rgba(0,0,0,.35)', flex: 1, justifyContent: 'flex-end' }, sheet: { borderTopLeftRadius: 20, borderTopRightRadius: 20, padding: 20 }, sheetTitle: { fontSize: 18, fontWeight: '800', marginBottom: 6 }, input: { borderRadius: 10, borderWidth: StyleSheet.hairlineWidth, marginTop: 14, minHeight: 100, padding: 12, textAlignVertical: 'top' }, validation: { color: LinxPalette.warning, marginTop: 8 }, sheetActions: { alignItems: 'center', flexDirection: 'row', justifyContent: 'space-between', marginTop: 16 },
});
