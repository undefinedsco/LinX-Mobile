import React, { useEffect, useMemo, useState } from 'react';
import {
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
import { Gesture, GestureDetector } from 'react-native-gesture-handler';
import Animated, {
  runOnJS,
  useAnimatedStyle,
  useSharedValue,
  withSpring,
} from 'react-native-reanimated';
import type {
  FilesStructuredCell,
  FilesStructuredProjection,
  FilesStructuredRow,
  StructuredViewStateV1,
} from '../contract';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';

const LANE_WIDTH = 282;
const CARD_STEP = 92;
type UpdateState = (update: (value: StructuredViewStateV1) => StructuredViewStateV1) => void;

export interface KanbanMove {
  row: FilesStructuredRow;
  cell: FilesStructuredCell;
}

export function StructuredKanban({
  projection,
  state,
  staging,
  onMove,
  onQuickCreate,
  onUpdate,
}: {
  projection: FilesStructuredProjection;
  state: StructuredViewStateV1;
  staging: boolean;
  onMove(items: KanbanMove[], lane: string): Promise<void>;
  onQuickCreate(lane: string, title: string): Promise<void>;
  onUpdate: UpdateState;
}) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const grouping = state.kanban.groupingPredicate ?? projection.predicates[0] ?? null;
  const [selected, setSelected] = useState<Set<string>>(() => new Set());
  const [multiSelect, setMultiSelect] = useState(false);
  const [createLane, setCreateLane] = useState<string | null>(null);
  const [createTitle, setCreateTitle] = useState('');

  const lanes = useMemo(() => {
    if (!grouping) return [];
    const discovered = new Map<string, FilesStructuredRow[]>();
    projection.rows.forEach(row => {
      const lane = cellFor(row, grouping)?.values[0]?.value ?? 'Unassigned';
      discovered.set(lane, [...(discovered.get(lane) ?? []), row]);
    });
    const laneIds = [
      ...state.kanban.laneOrder.filter(lane => discovered.has(lane)),
      ...[...discovered.keys()].filter(lane => !state.kanban.laneOrder.includes(lane)),
    ];
    return laneIds.map(lane => {
      const rows = discovered.get(lane) ?? [];
      const order = state.kanban.cardOrder[lane] ?? [];
      const ranked = new Map(order.map((subject, index) => [subject, index]));
      return [lane, [...rows].sort((left, right) => (
        (ranked.get(left.subject.value) ?? Number.MAX_SAFE_INTEGER)
        - (ranked.get(right.subject.value) ?? Number.MAX_SAFE_INTEGER)
      ))] as const;
    });
  }, [grouping, projection.rows, state.kanban.cardOrder, state.kanban.laneOrder]);

  useEffect(() => {
    const subjects = new Set(projection.rows.map(row => row.subject.value));
    setSelected(current => new Set([...current].filter(subject => subjects.has(subject))));
  }, [projection.rows]);

  if (!grouping) {
    return <View style={styles.center}><Text style={{ color: colors.secondaryText }}>No grouping predicate.</Text></View>;
  }

  const selectCard = (subjectUri: string) => setSelected(current => {
    if (!multiSelect) return new Set([subjectUri]);
    const next = new Set(current);
    if (next.has(subjectUri)) next.delete(subjectUri);
    else next.add(subjectUri);
    return next;
  });

  const moveRows = async (source: FilesStructuredRow, laneIndex: number, targetIndex: number) => {
    if (targetIndex < 0 || targetIndex >= lanes.length || targetIndex === laneIndex || staging) return;
    const targets = selected.has(source.subject.value) && selected.size > 1
      ? projection.rows.filter(row => selected.has(row.subject.value))
      : [source];
    await onMove(targets.map(row => ({
      row,
      cell: cellFor(row, grouping) ?? emptyCell(row, grouping),
    })), lanes[targetIndex][0]);
  };

  const reorder = (lane: string, rows: FilesStructuredRow[], sourceIndex: number, offset: number) => {
    const targetIndex = clamp(sourceIndex + offset, 0, rows.length - 1);
    if (targetIndex === sourceIndex) return;
    const subjects = rows.map(row => row.subject.value);
    const [moved] = subjects.splice(sourceIndex, 1);
    subjects.splice(targetIndex, 0, moved);
    onUpdate(current => ({
      ...current,
      kanban: {
        ...current.kanban,
        cardOrder: { ...current.kanban.cardOrder, [lane]: subjects },
      },
    }));
  };

  const handleDrop = (row: FilesStructuredRow, lane: string, laneIndex: number, rowIndex: number, dx: number, dy: number) => {
    const laneOffset = Math.round(dx / LANE_WIDTH);
    if (laneOffset !== 0) {
      moveRows(row, laneIndex, clamp(laneIndex + laneOffset, 0, lanes.length - 1)).catch(() => undefined);
      return;
    }
    reorder(lane, lanes[laneIndex][1], rowIndex, Math.round(dy / CARD_STEP));
  };

  const toggleLane = (lane: string) => onUpdate(current => {
    const collapsed = new Set(current.kanban.collapsedLaneIds);
    if (collapsed.has(lane)) collapsed.delete(lane);
    else collapsed.add(lane);
    return { ...current, kanban: { ...current.kanban, collapsedLaneIds: [...collapsed] } };
  });

  const moveSelected = (direction: -1 | 1) => {
    if (selected.size === 0) return;
    const selectedRows = projection.rows.filter(row => selected.has(row.subject.value));
    const currentIndices = selectedRows.map(row => lanes.findIndex(([, rows]) => rows.some(value => value.subject.value === row.subject.value)));
    const targetIndex = direction < 0 ? Math.min(...currentIndices) - 1 : Math.max(...currentIndices) + 1;
    if (targetIndex < 0 || targetIndex >= lanes.length) return;
    onMove(selectedRows.map(row => ({
      row,
      cell: cellFor(row, grouping) ?? emptyCell(row, grouping),
    })), lanes[targetIndex][0]).catch(() => undefined);
  };

  const submitCreate = async () => {
    const title = createTitle.trim();
    if (!createLane || !title) return;
    await onQuickCreate(createLane, title);
    setCreateLane(null);
    setCreateTitle('');
  };

  return (
    <View style={styles.container}>
      <ScrollView horizontal contentContainerStyle={styles.predicateBar} showsHorizontalScrollIndicator={false}>
        {projection.predicates.map(predicate => (
          <Pressable
            accessibilityRole="button"
            accessibilityState={{ selected: predicate === grouping }}
            key={predicate}
            onPress={() => onUpdate(current => ({
              ...current,
              kanban: { ...current.kanban, groupingPredicate: predicate },
            }))}
            style={[styles.chip, predicate === grouping && styles.selected]}>
            <Text style={[{ color: colors.text }, predicate === grouping && styles.selectedText]}>{shortName(predicate)}</Text>
          </Pressable>
        ))}
      </ScrollView>
      <View style={styles.actions}>
        <Action label={multiSelect ? 'Multi ✓' : 'Multi'} onPress={() => setMultiSelect(value => !value)} />
        <Text style={[styles.count, { color: colors.secondaryText }]}>{selected.size} selected</Text>
        <Action disabled={selected.size === 0 || staging} label="← Selected" onPress={() => moveSelected(-1)} />
        <Action disabled={selected.size === 0 || staging} label="Selected →" onPress={() => moveSelected(1)} />
      </View>
      <Text style={[styles.hint, { color: colors.secondaryText }]}>Long-press and drag horizontally to change lane, or vertically to reorder on this device.</Text>
      <FlatList
        contentContainerStyle={styles.lanes}
        data={lanes}
        horizontal
        initialNumToRender={3}
        keyExtractor={item => item[0]}
        removeClippedSubviews
        renderItem={({ item: [lane, rows], index: laneIndex }) => {
          const collapsed = state.kanban.collapsedLaneIds.includes(lane);
          return (
            <View style={[styles.lane, { backgroundColor: colors.surface, borderColor: colors.border }]}>
              <View style={styles.laneHeader}>
                <Pressable accessibilityRole="button" onPress={() => toggleLane(lane)} style={styles.laneTitleAction}>
                  <Text numberOfLines={1} style={[styles.laneTitle, { color: colors.text }]}>{collapsed ? '▸' : '▾'} {lane} · {rows.length}</Text>
                </Pressable>
                <Action disabled={staging} label="＋" onPress={() => setCreateLane(lane)} />
              </View>
              {collapsed ? null : (
                <FlatList
                  data={rows}
                  initialNumToRender={12}
                  keyExtractor={row => row.subject.value}
                  removeClippedSubviews
                  renderItem={({ item: row, index: rowIndex }) => (
                    <KanbanCard
                      colors={colors}
                      disabled={staging}
                      laneIndex={laneIndex}
                      lanesCount={lanes.length}
                      onAccessibilityMove={direction => moveRows(row, laneIndex, laneIndex + direction).catch(() => undefined)}
                      onDrop={(dx, dy) => handleDrop(row, lane, laneIndex, rowIndex, dx, dy)}
                      onSelect={() => selectCard(row.subject.value)}
                      pending={(cellFor(row, grouping) ?? emptyCell(row, grouping)).pending}
                      row={row}
                      selected={selected.has(row.subject.value)}
                    />
                  )}
                />
              )}
            </View>
          );
        }}
      />

      <Modal animationType="slide" onRequestClose={() => setCreateLane(null)} transparent visible={createLane !== null}>
        <View style={styles.backdrop}>
          <View style={[styles.sheet, { backgroundColor: colors.backgroundAlt }]}>
            <Text style={[styles.sheetTitle, { color: colors.text }]}>Quick create in {createLane}</Text>
            <TextInput
              accessibilityLabel="New Kanban card title"
              autoFocus
              onChangeText={setCreateTitle}
              placeholder="Title"
              placeholderTextColor={colors.secondaryText}
              style={[styles.input, { borderColor: colors.border, color: colors.text }]}
              value={createTitle}
            />
            <View style={styles.sheetActions}>
              <Action label="Cancel" onPress={() => setCreateLane(null)} />
              <Action disabled={!createTitle.trim() || staging} label="Stage proposal" onPress={() => submitCreate().catch(() => undefined)} />
            </View>
          </View>
        </View>
      </Modal>
    </View>
  );
}

function KanbanCard({
  colors,
  disabled,
  laneIndex,
  lanesCount,
  onAccessibilityMove,
  onDrop,
  onSelect,
  pending,
  row,
  selected,
}: {
  colors: ReturnType<typeof linxColors>;
  disabled: boolean;
  laneIndex: number;
  lanesCount: number;
  onAccessibilityMove(direction: -1 | 1): void;
  onDrop(dx: number, dy: number): void;
  onSelect(): void;
  pending: boolean;
  row: FilesStructuredRow;
  selected: boolean;
}) {
  const translateX = useSharedValue(0);
  const translateY = useSharedValue(0);
  const dragging = useSharedValue(false);
  const animatedStyle = useAnimatedStyle(() => ({
    opacity: dragging.value ? 0.82 : 1,
    transform: [{ translateX: translateX.value }, { translateY: translateY.value }],
  }));
  const drag = useMemo(() => Gesture.Pan()
    .enabled(!disabled)
    .activateAfterLongPress(220)
    .onBegin(() => { dragging.value = true; })
    .onUpdate(event => {
      translateX.value = event.translationX;
      translateY.value = event.translationY;
    })
    .onFinalize((_event, success) => {
      const dx = translateX.value;
      const dy = translateY.value;
      dragging.value = false;
      translateX.value = withSpring(0, { damping: 18, stiffness: 220 });
      translateY.value = withSpring(0, { damping: 18, stiffness: 220 });
      if (success) runOnJS(onDrop)(dx, dy);
    }), [disabled, dragging, onDrop, translateX, translateY]);
  const tap = useMemo(() => Gesture.Tap().onEnd((_event, success) => {
    if (success) runOnJS(onSelect)();
  }), [onSelect]);
  const gesture = useMemo(() => Gesture.Exclusive(drag, tap), [drag, tap]);

  return (
    <GestureDetector gesture={gesture}>
      <Animated.View
        accessibilityActions={[
          ...(laneIndex > 0 ? [{ name: 'decrement' as const, label: 'Move to previous lane' }] : []),
          ...(laneIndex < lanesCount - 1 ? [{ name: 'increment' as const, label: 'Move to next lane' }] : []),
        ]}
        accessibilityLabel={`Kanban card ${shortName(row.subject.value)}`}
        accessibilityRole="button"
        onAccessibilityTap={onSelect}
        onAccessibilityAction={event => {
          if (event.nativeEvent.actionName === 'decrement') onAccessibilityMove(-1);
          if (event.nativeEvent.actionName === 'increment') onAccessibilityMove(1);
        }}
        style={[
          styles.card,
          animatedStyle,
          {
            borderColor: selected ? LinxPalette.accent : colors.border,
          },
          selected && styles.selectedCard,
          pending && styles.pending,
        ]}>
        <Text numberOfLines={2} style={[styles.cardTitle, { color: colors.text }]}>{shortName(row.subject.value)}{pending ? ' *' : ''}</Text>
        <Text numberOfLines={2} style={{ color: colors.secondaryText }}>
          {row.cells.slice(0, 2).map(cell => `${shortName(cell.predicate.value)}: ${cell.values.map(value => value.value).join(', ') || '—'}`).join('\n')}
        </Text>
      </Animated.View>
    </GestureDetector>
  );
}

function Action({ label, disabled = false, onPress }: { label: string; disabled?: boolean; onPress(): void }) {
  return (
    <Pressable accessibilityRole="button" accessibilityState={{ disabled }} disabled={disabled} onPress={onPress} style={[styles.actionButton, disabled && styles.disabled]}>
      <Text style={styles.action}>{label}</Text>
    </Pressable>
  );
}

function cellFor(row: FilesStructuredRow, predicate: string) {
  return row.cells.find(cell => cell.predicate.value === predicate);
}

function emptyCell(row: FilesStructuredRow, predicate: string): FilesStructuredCell {
  return {
    subject: row.subject,
    predicate: { termType: 'named-node', value: predicate },
    values: [],
    valueKind: 'scalar',
    pending: false,
  };
}

function shortName(value: string) {
  const pieces = value.split(/[/#]/).filter(Boolean);
  return pieces.at(-1) ?? value;
}

function clamp(value: number, minimum: number, maximum: number) {
  'worklet';
  return Math.min(maximum, Math.max(minimum, value));
}

const styles = StyleSheet.create({
  action: { color: LinxPalette.accent, fontWeight: '700' },
  actionButton: { justifyContent: 'center', minHeight: 40, paddingHorizontal: 8 },
  actions: { alignItems: 'center', flexDirection: 'row', gap: 4, paddingHorizontal: 8 },
  backdrop: { backgroundColor: 'rgba(0,0,0,.35)', flex: 1, justifyContent: 'flex-end' },
  card: { borderRadius: 10, borderWidth: StyleSheet.hairlineWidth, marginBottom: 8, minHeight: 82, padding: 10 },
  cardTitle: { fontWeight: '700', marginBottom: 5 },
  center: { alignItems: 'center', flex: 1, justifyContent: 'center' },
  chip: { borderRadius: 999, paddingHorizontal: 12, paddingVertical: 8 },
  container: { flex: 1 },
  count: { flex: 1, fontSize: 11 },
  disabled: { opacity: 0.3 },
  hint: { fontSize: 11, paddingBottom: 5, paddingHorizontal: 10 },
  input: { borderRadius: 10, borderWidth: StyleSheet.hairlineWidth, marginTop: 14, minHeight: 48, paddingHorizontal: 12 },
  lane: { borderRadius: 12, borderWidth: StyleSheet.hairlineWidth, maxHeight: '100%', padding: 10, width: 270 },
  laneHeader: { alignItems: 'center', flexDirection: 'row', marginBottom: 6 },
  laneTitle: { fontSize: 15, fontWeight: '800' },
  laneTitleAction: { flex: 1, minHeight: 40, justifyContent: 'center' },
  lanes: { gap: 12, padding: 12 },
  pending: { backgroundColor: 'rgba(238,179,35,.14)' },
  predicateBar: { gap: 8, padding: 10 },
  selected: { backgroundColor: LinxPalette.accent },
  selectedCard: { borderWidth: 3 },
  selectedText: { color: '#fff' },
  sheet: { borderTopLeftRadius: 20, borderTopRightRadius: 20, padding: 20 },
  sheetActions: { alignItems: 'center', flexDirection: 'row', gap: 8, justifyContent: 'flex-end', marginTop: 16 },
  sheetTitle: { fontSize: 18, fontWeight: '800', marginBottom: 6 },
});
