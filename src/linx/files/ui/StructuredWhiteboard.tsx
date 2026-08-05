import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Modal,
  Pressable,
  ScrollView,
  StyleSheet,
  Text,
  TextInput,
  useColorScheme,
  View,
  type LayoutChangeEvent,
  type ViewStyle,
} from 'react-native';
import { Canvas, Group, Line, RoundedRect } from '@shopify/react-native-skia';
import { Gesture, GestureDetector } from 'react-native-gesture-handler';
import Animated, {
  runOnJS,
  useAnimatedStyle,
  useSharedValue,
} from 'react-native-reanimated';
import type {
  FilesStructuredProjection,
  StructuredViewStateV1,
} from '../contract';
import { LinxPalette, linxColors } from '../../ui/LinxPalette';

const WORLD_WIDTH = 2400;
const WORLD_HEIGHT = 1800;
const DEFAULT_NODE_WIDTH = 220;
const DEFAULT_NODE_HEIGHT = 120;
const HISTORY_LIMIT = 50;

type WhiteboardState = StructuredViewStateV1['whiteboard'];
type WhiteboardNode = WhiteboardState['nodes'][number];
type UpdateState = (update: (value: StructuredViewStateV1) => StructuredViewStateV1) => void;

export interface StructuredWhiteboardProps {
  projection: FilesStructuredProjection;
  state: StructuredViewStateV1;
  staging: boolean;
  onUpdate: UpdateState;
  onQuickCreate(title: string): Promise<void>;
  onStageRelation(input: {
    fromSubjectUri: string;
    toSubjectUri: string;
    predicate: string;
  }): Promise<void>;
}

export function StructuredWhiteboard({
  projection,
  state,
  staging,
  onUpdate,
  onQuickCreate,
  onStageRelation,
}: StructuredWhiteboardProps) {
  const isDark = useColorScheme() === 'dark';
  const colors = linxColors(isDark);
  const [interactionMode, setInteractionMode] = useState<'select' | 'pan'>('select');
  const [multiSelect, setMultiSelect] = useState(false);
  const [selected, setSelected] = useState<Set<string>>(() => new Set());
  const [createVisible, setCreateVisible] = useState(false);
  const [createTitle, setCreateTitle] = useState('');
  const [linkVisible, setLinkVisible] = useState(false);
  const [linkPredicate, setLinkPredicate] = useState('');
  const [linkSaving, setLinkSaving] = useState(false);
  const [historyActions, setHistoryActions] = useState({canUndo: false, canRedo: false});
  const [viewport, setViewport] = useState({ width: 0, height: 0 });
  const currentRef = useRef(state.whiteboard);
  const undoRef = useRef<WhiteboardState[]>([]);
  const redoRef = useRef<WhiteboardState[]>([]);

  const visibleRows = useMemo(() => projection.rows.filter(
    row => !state.whiteboard.hiddenSubjectUris.includes(row.subject.value),
  ), [projection.rows, state.whiteboard.hiddenSubjectUris]);
  const nodes = useMemo(() => materializeNodes(visibleRows.map(row => row.subject.value), state.whiteboard), [
    state.whiteboard,
    visibleRows,
  ]);
  const nodeBySubject = useMemo(
    () => new Map(nodes.map(node => [node.subjectUri, node])),
    [nodes],
  );

  useEffect(() => {
    currentRef.current = state.whiteboard;
  }, [state.whiteboard]);

  useEffect(() => {
    const visible = new Set(visibleRows.map(row => row.subject.value));
    setSelected(current => new Set([...current].filter(subject => visible.has(subject))));
  }, [visibleRows]);

  const commit = (next: WhiteboardState, recordHistory = true) => {
    const current = currentRef.current;
    if (recordHistory) {
      undoRef.current = [...undoRef.current.slice(-(HISTORY_LIMIT - 1)), current];
      redoRef.current = [];
      setHistoryActions({canUndo: true, canRedo: false});
    }
    currentRef.current = next;
    onUpdate(value => ({ ...value, whiteboard: next }));
  };

  const updateCamera = useCallback((camera: WhiteboardState['camera']) => {
    const next = { ...currentRef.current, camera };
    currentRef.current = next;
    onUpdate(value => ({ ...value, whiteboard: next }));
  }, [onUpdate]);

  const updateNodes = (update: (current: WhiteboardNode[]) => WhiteboardNode[]) => {
    const current = currentRef.current;
    const materialized = materializeNodes(
      visibleRows.map(row => row.subject.value),
      current,
    );
    commit({ ...current, nodes: update(materialized) });
  };

  const selectNode = (subjectUri: string) => {
    setSelected(current => {
      if (!multiSelect) return new Set([subjectUri]);
      const next = new Set(current);
      if (next.has(subjectUri)) next.delete(subjectUri);
      else next.add(subjectUri);
      return next;
    });
  };
  const clearSelection = () => setSelected(new Set());

  const moveNode = (subjectUri: string, x: number, y: number, deltaX: number, deltaY: number) => {
    const selectedSubjects = selected.has(subjectUri) && selected.size > 1
      ? selected
      : new Set([subjectUri]);
    const sourceNode = nodeBySubject.get(subjectUri);
    const groupSubjects = sourceNode?.groupId
      ? new Set(nodes.filter(node => node.groupId === sourceNode.groupId).map(node => node.subjectUri))
      : new Set<string>();
    const affected = new Set([...selectedSubjects, ...groupSubjects]);
    updateNodes(current => current.map(node => {
      if (node.subjectUri === subjectUri) return { ...node, x, y };
      return affected.has(node.subjectUri)
        ? { ...node, x: node.x + deltaX, y: node.y + deltaY }
        : node;
    }));
  };

  const resizeSelected = (factor: number) => updateNodes(current => current.map(node => (
    selected.has(node.subjectUri)
      ? {
        ...node,
        width: clamp(node.width * factor, 140, 520),
        height: clamp(node.height * factor, 88, 360),
      }
      : node
  )));

  const arrange = () => updateNodes(current => current.map((node, index) => ({
    ...node,
    x: 32 + (index % 4) * 252,
    y: 32 + Math.floor(index / 4) * 156,
    zIndex: index,
  })));

  const groupSelected = () => {
    if (selected.size < 2) return;
    const id = `group-${Date.now().toString(36)}`;
    const current = currentRef.current;
    const materialized = materializeNodes(visibleRows.map(row => row.subject.value), current);
    commit({
      ...current,
      groups: [...current.groups, { id, title: `Group ${current.groups.length + 1}`, color: '#697A8F' }],
      nodes: materialized.map(node => selected.has(node.subjectUri) ? { ...node, groupId: id } : node),
    });
  };

  const ungroupSelected = () => {
    const current = currentRef.current;
    const materialized = materializeNodes(visibleRows.map(row => row.subject.value), current);
    const groupIds = new Set(materialized.filter(node => selected.has(node.subjectUri)).map(node => node.groupId).filter(Boolean));
    commit({
      ...current,
      groups: current.groups.filter(group => !groupIds.has(group.id)),
      nodes: materialized.map(node => groupIds.has(node.groupId) ? { ...node, groupId: null } : node),
    });
  };

  const changeLayer = (front: boolean) => updateNodes(current => {
    const edge = current.reduce(
      (value, node) => front ? Math.max(value, node.zIndex) : Math.min(value, node.zIndex),
      front ? 0 : 0,
    );
    return current.map((node, index) => selected.has(node.subjectUri)
      ? { ...node, zIndex: edge + (front ? index + 1 : -(index + 1)) }
      : node);
  });

  const deleteSelected = () => {
    if (selected.size === 0) return;
    const current = currentRef.current;
    const hidden = new Set([...current.hiddenSubjectUris, ...selected]);
    const remainingNodes = current.nodes.filter(node => !selected.has(node.subjectUri));
    const usedGroups = new Set(remainingNodes.map(node => node.groupId).filter(Boolean));
    commit({
      ...current,
      hiddenSubjectUris: [...hidden],
      nodes: remainingNodes,
      groups: current.groups.filter(group => usedGroups.has(group.id)),
      relations: current.relations.filter(relation => (
        !selected.has(relation.fromSubjectUri) && !selected.has(relation.toSubjectUri)
      )),
    });
    setSelected(new Set());
  };

  const undo = () => {
    const previous = undoRef.current.at(-1);
    if (!previous) return;
    undoRef.current = undoRef.current.slice(0, -1);
    redoRef.current = [...redoRef.current, currentRef.current];
    currentRef.current = previous;
    onUpdate(value => ({ ...value, whiteboard: previous }));
    setHistoryActions({
      canUndo: undoRef.current.length > 0,
      canRedo: redoRef.current.length > 0,
    });
  };

  const redo = () => {
    const next = redoRef.current.at(-1);
    if (!next) return;
    redoRef.current = redoRef.current.slice(0, -1);
    undoRef.current = [...undoRef.current, currentRef.current];
    currentRef.current = next;
    onUpdate(value => ({ ...value, whiteboard: next }));
    setHistoryActions({
      canUndo: undoRef.current.length > 0,
      canRedo: redoRef.current.length > 0,
    });
  };

  const addRelation = (predicate: string | null) => {
    const [fromSubjectUri, toSubjectUri] = [...selected];
    if (!fromSubjectUri || !toSubjectUri) return;
    const current = currentRef.current;
    const relation = {
      id: `relation-${Date.now().toString(36)}`,
      fromSubjectUri,
      toSubjectUri,
      label: predicate ? shortName(predicate) : null,
      predicate,
    };
    commit({ ...current, relations: [...current.relations, relation] });
    setLinkVisible(false);
    setLinkPredicate('');
  };

  const stageDataRelation = async () => {
    const [fromSubjectUri, toSubjectUri] = [...selected];
    const predicate = linkPredicate.trim();
    if (!fromSubjectUri || !toSubjectUri || !isAbsoluteHttpUri(predicate)) return;
    setLinkSaving(true);
    try {
      await onStageRelation({ fromSubjectUri, toSubjectUri, predicate });
      addRelation(predicate);
    } finally {
      setLinkSaving(false);
    }
  };

  const createCard = async (title: string) => {
    const value = title.trim();
    if (!value) return;
    await onQuickCreate(value);
    setCreateTitle('');
    setCreateVisible(false);
  };

  const copySelected = () => {
    const source = visibleRows.find(row => selected.has(row.subject.value));
    if (!source || staging) return;
    createCard(`Copy of ${shortName(source.subject.value)}`).catch(() => undefined);
  };

  const groupBounds = useMemo(() => state.whiteboard.groups.flatMap(group => {
    const grouped = nodes.filter(node => node.groupId === group.id);
    if (grouped.length === 0) return [];
    const left = Math.min(...grouped.map(node => node.x)) - 14;
    const top = Math.min(...grouped.map(node => node.y)) - 14;
    const right = Math.max(...grouped.map(node => node.x + node.width)) + 14;
    const bottom = Math.max(...grouped.map(node => node.y + node.height)) + 14;
    return [{ group, x: left, y: top, width: right - left, height: bottom - top }];
  }), [nodes, state.whiteboard.groups]);

  const cameraX = useSharedValue(state.whiteboard.camera.x);
  const cameraY = useSharedValue(state.whiteboard.camera.y);
  const cameraZoom = useSharedValue(state.whiteboard.camera.zoom);
  const panStartX = useSharedValue(0);
  const panStartY = useSharedValue(0);
  const pinchStartZoom = useSharedValue(1);

  useEffect(() => {
    cameraX.value = state.whiteboard.camera.x;
    cameraY.value = state.whiteboard.camera.y;
    cameraZoom.value = state.whiteboard.camera.zoom;
  }, [cameraX, cameraY, cameraZoom, state.whiteboard.camera]);

  const worldStyle = useAnimatedStyle(() => ({
    transform: [
      { translateX: cameraX.value },
      { translateY: cameraY.value },
      { scale: cameraZoom.value },
    ],
  }));

  const panGesture = useMemo(() => Gesture.Pan()
    .enabled(interactionMode === 'pan')
    .onBegin(() => {
      panStartX.value = cameraX.value;
      panStartY.value = cameraY.value;
    })
    .onUpdate(event => {
      cameraX.value = panStartX.value + event.translationX;
      cameraY.value = panStartY.value + event.translationY;
    })
    .onFinalize((_event, success) => {
      if (success) runOnJS(updateCamera)({ x: cameraX.value, y: cameraY.value, zoom: cameraZoom.value });
    }), [cameraX, cameraY, cameraZoom, interactionMode, panStartX, panStartY, updateCamera]);

  const pinchGesture = useMemo(() => Gesture.Pinch()
    .onBegin(() => {
      pinchStartZoom.value = cameraZoom.value;
    })
    .onUpdate(event => {
      cameraZoom.value = clamp(pinchStartZoom.value * event.scale, 0.25, 3);
    })
    .onFinalize((_event, success) => {
      if (success) runOnJS(updateCamera)({ x: cameraX.value, y: cameraY.value, zoom: cameraZoom.value });
    }), [cameraX, cameraY, cameraZoom, pinchStartZoom, updateCamera]);

  const backgroundTap = useMemo(() => Gesture.Tap().onEnd((_event, success) => {
    if (success && interactionMode === 'select') runOnJS(clearSelection)();
  }), [interactionMode]);

  const boardGesture = useMemo(
    () => Gesture.Simultaneous(panGesture, pinchGesture, backgroundTap),
    [backgroundTap, panGesture, pinchGesture],
  );

  const setZoom = (next: number) => {
    const zoom = clamp(next, 0.25, 3);
    cameraZoom.value = zoom;
    updateCamera({ x: cameraX.value, y: cameraY.value, zoom });
  };

  const handleLayout = (event: LayoutChangeEvent) => setViewport(event.nativeEvent.layout);
  const selectedCount = selected.size;
  return (
    <View style={styles.container}>
      <ScrollView
        horizontal
        contentContainerStyle={styles.toolbar}
        showsHorizontalScrollIndicator={false}>
        <Tool label={interactionMode === 'pan' ? 'Pan ✓' : 'Pan'} onPress={() => setInteractionMode('pan')} />
        <Tool label={interactionMode === 'select' ? 'Select ✓' : 'Select'} onPress={() => setInteractionMode('select')} />
        <Tool label={multiSelect ? 'Multi ✓' : 'Multi'} onPress={() => setMultiSelect(value => !value)} />
        <Tool label="−" onPress={() => setZoom(cameraZoom.value - 0.2)} />
        <Text style={[styles.zoom, { color: colors.text }]}>{Math.round(state.whiteboard.camera.zoom * 100)}%</Text>
        <Tool label="＋" onPress={() => setZoom(cameraZoom.value + 0.2)} />
        <Tool label="Arrange" onPress={arrange} />
        <Tool label="New" disabled={staging} onPress={() => setCreateVisible(true)} />
        <Tool label="Copy" disabled={selectedCount !== 1 || staging} onPress={copySelected} />
        <Tool label="Group" disabled={selectedCount < 2} onPress={groupSelected} />
        <Tool label="Ungroup" disabled={selectedCount === 0} onPress={ungroupSelected} />
        <Tool label="Size −" disabled={selectedCount === 0} onPress={() => resizeSelected(0.88)} />
        <Tool label="Size ＋" disabled={selectedCount === 0} onPress={() => resizeSelected(1.12)} />
        <Tool label="Back" disabled={selectedCount === 0} onPress={() => changeLayer(false)} />
        <Tool label="Front" disabled={selectedCount === 0} onPress={() => changeLayer(true)} />
        <Tool label="Link" disabled={selectedCount !== 2} onPress={() => setLinkVisible(true)} />
        <Tool label="Delete" disabled={selectedCount === 0} onPress={deleteSelected} />
        <Tool label="Undo" disabled={!historyActions.canUndo} onPress={undo} />
        <Tool label="Redo" disabled={!historyActions.canRedo} onPress={redo} />
      </ScrollView>
      <Text style={[styles.hint, { color: colors.secondaryText }]}>Long-press a card to move it. Pinch to zoom. Pan mode moves the canvas.</Text>
      <GestureDetector gesture={boardGesture}>
        <View
          accessibilityLabel="Structured whiteboard canvas"
          onLayout={handleLayout}
          style={[styles.viewport, isDark ? styles.viewportDark : styles.viewportLight]}>
          <Animated.View
            style={[
              styles.world,
              { transformOrigin: [0, 0, 0] } as ViewStyle,
              worldStyle,
            ]}>
            <Canvas pointerEvents="none" style={styles.canvas}>
              <Group>
                {gridLines().map(line => (
                  <Line
                    color={isDark ? '#24303B' : '#DDE4EA'}
                    key={line.key}
                    p1={line.p1}
                    p2={line.p2}
                    strokeWidth={1}
                  />
                ))}
              </Group>
              <Group>
                {groupBounds.map(value => (
                  <RoundedRect
                    color={`${normalizeHex(value.group.color)}26`}
                    height={value.height}
                    key={value.group.id}
                    r={18}
                    width={value.width}
                    x={value.x}
                    y={value.y}
                  />
                ))}
                {state.whiteboard.relations.map(relation => {
                  const from = nodeBySubject.get(relation.fromSubjectUri);
                  const to = nodeBySubject.get(relation.toSubjectUri);
                  if (!from || !to) return null;
                  return (
                    <Line
                      color={relation.predicate ? LinxPalette.accent : '#697A8F'}
                      key={relation.id}
                      p1={{ x: from.x + from.width / 2, y: from.y + from.height / 2 }}
                      p2={{ x: to.x + to.width / 2, y: to.y + to.height / 2 }}
                      strokeWidth={relation.predicate ? 3 : 2}
                    />
                  );
                })}
              </Group>
            </Canvas>
            {groupBounds.map(value => (
              <Text
                key={`title-${value.group.id}`}
                pointerEvents="none"
                style={[styles.groupTitle, { color: colors.secondaryText, left: value.x + 10, top: value.y + 4 }]}>
                {value.group.title}
              </Text>
            ))}
            {[...nodes].sort((left, right) => left.zIndex - right.zIndex).map(node => (
              <WhiteboardCard
                colors={colors}
                interactionMode={interactionMode}
                key={node.subjectUri}
                node={node}
                onCommit={moveNode}
                onSelect={selectNode}
                row={projection.rows.find(row => row.subject.value === node.subjectUri)}
                selected={selected.has(node.subjectUri)}
                zoom={state.whiteboard.camera.zoom}
              />
            ))}
          </Animated.View>
          {nodes.length === 0 ? (
            <View pointerEvents="none" style={styles.empty}>
              <Text style={{ color: colors.secondaryText }}>No cards on this device's board.</Text>
            </View>
          ) : null}
          {viewport.width > 0 ? (
            <Text pointerEvents="none" style={[styles.viewportSize, { color: colors.secondaryText }]}>
              {Math.round(viewport.width)}×{Math.round(viewport.height)}
            </Text>
          ) : null}
        </View>
      </GestureDetector>
      <Text style={[styles.selection, { color: colors.secondaryText }]}>{selectedCount} selected</Text>

      <Modal animationType="slide" onRequestClose={() => setCreateVisible(false)} transparent visible={createVisible}>
        <View style={styles.backdrop}>
          <View style={[styles.sheet, { backgroundColor: colors.backgroundAlt }]}>
            <Text style={[styles.sheetTitle, { color: colors.text }]}>Quick create subject</Text>
            <TextInput
              accessibilityLabel="New subject title"
              autoFocus
              onChangeText={setCreateTitle}
              placeholder="Title"
              placeholderTextColor={colors.secondaryText}
              style={[styles.input, { borderColor: colors.border, color: colors.text }]}
              value={createTitle}
            />
            <View style={styles.sheetActions}>
              <Tool label="Cancel" onPress={() => setCreateVisible(false)} />
              <Tool disabled={!createTitle.trim() || staging} label="Stage proposal" onPress={() => createCard(createTitle).catch(() => undefined)} />
            </View>
          </View>
        </View>
      </Modal>

      <Modal animationType="slide" onRequestClose={() => setLinkVisible(false)} transparent visible={linkVisible}>
        <View style={styles.backdrop}>
          <View style={[styles.sheet, { backgroundColor: colors.backgroundAlt }]}>
            <Text style={[styles.sheetTitle, { color: colors.text }]}>Connect selected subjects</Text>
            <Text style={{ color: colors.secondaryText }}>A visual link stays on this device. A predicate link stages a canonical proposal.</Text>
            <TextInput
              accessibilityLabel="Relation predicate URI"
              autoCapitalize="none"
              autoCorrect={false}
              onChangeText={setLinkPredicate}
              placeholder="https://schema.org/knows"
              placeholderTextColor={colors.secondaryText}
              style={[styles.input, { borderColor: colors.border, color: colors.text }]}
              value={linkPredicate}
            />
            {linkPredicate && !isAbsoluteHttpUri(linkPredicate.trim()) ? <Text style={styles.validation}>Enter an absolute HTTP(S) predicate URI.</Text> : null}
            <View style={styles.sheetActions}>
              <Tool label="Cancel" onPress={() => setLinkVisible(false)} />
              <Tool label="Visual only" onPress={() => addRelation(null)} />
              <Tool disabled={linkSaving || staging || !isAbsoluteHttpUri(linkPredicate.trim())} label="Stage data link" onPress={() => stageDataRelation().catch(() => undefined)} />
            </View>
          </View>
        </View>
      </Modal>
    </View>
  );
}

function WhiteboardCard({
  colors,
  interactionMode,
  node,
  onCommit,
  onSelect,
  row,
  selected,
  zoom,
}: {
  colors: ReturnType<typeof linxColors>;
  interactionMode: 'select' | 'pan';
  node: WhiteboardNode;
  onCommit(subjectUri: string, x: number, y: number, deltaX: number, deltaY: number): void;
  onSelect(subjectUri: string): void;
  row: FilesStructuredProjection['rows'][number] | undefined;
  selected: boolean;
  zoom: number;
}) {
  const x = useSharedValue(node.x);
  const y = useSharedValue(node.y);
  const startX = useSharedValue(node.x);
  const startY = useSharedValue(node.y);

  useEffect(() => {
    x.value = node.x;
    y.value = node.y;
  }, [node.x, node.y, x, y]);

  const style = useAnimatedStyle(() => ({ left: x.value, top: y.value }));
  const drag = useMemo(() => Gesture.Pan()
    .enabled(interactionMode === 'select')
    .activateAfterLongPress(180)
    .onBegin(() => {
      startX.value = x.value;
      startY.value = y.value;
    })
    .onUpdate(event => {
      x.value = startX.value + event.translationX / Math.max(zoom, 0.25);
      y.value = startY.value + event.translationY / Math.max(zoom, 0.25);
    })
    .onFinalize((_event, success) => {
      if (success) {
        runOnJS(onCommit)(
          node.subjectUri,
          x.value,
          y.value,
          x.value - startX.value,
          y.value - startY.value,
        );
      }
    }), [interactionMode, node.subjectUri, onCommit, startX, startY, x, y, zoom]);
  const tap = useMemo(() => Gesture.Tap().onEnd((_event, success) => {
    if (success && interactionMode === 'select') runOnJS(onSelect)(node.subjectUri);
  }), [interactionMode, node.subjectUri, onSelect]);
  const gesture = useMemo(() => Gesture.Exclusive(drag, tap), [drag, tap]);

  return (
    <GestureDetector gesture={gesture}>
      <Animated.View
        accessibilityLabel={`Whiteboard card ${shortName(node.subjectUri)}`}
        accessibilityRole="button"
        onAccessibilityTap={() => onSelect(node.subjectUri)}
        style={[
          styles.card,
          style,
          {
            backgroundColor: colors.surface,
            borderColor: selected ? LinxPalette.accent : colors.border,
            height: node.height,
            width: node.width,
            zIndex: node.zIndex,
          },
          selected && styles.selectedCard,
        ]}>
        <Text numberOfLines={2} style={[styles.cardTitle, { color: colors.text }]}>{shortName(node.subjectUri)}</Text>
        <Text numberOfLines={4} style={{ color: colors.secondaryText }}>
          {row?.cells.slice(0, 3).map(cell => `${shortName(cell.predicate.value)}: ${cell.values.map(value => value.value).join(', ') || '—'}${cell.pending ? ' *' : ''}`).join('\n')}
        </Text>
      </Animated.View>
    </GestureDetector>
  );
}

function Tool({ label, disabled = false, onPress }: { label: string; disabled?: boolean; onPress(): void }) {
  return (
    <Pressable
      accessibilityRole="button"
      accessibilityState={{ disabled }}
      disabled={disabled}
      onPress={onPress}
      style={[styles.tool, disabled && styles.disabled]}>
      <Text style={styles.toolText}>{label}</Text>
    </Pressable>
  );
}

function materializeNodes(subjectUris: readonly string[], whiteboard: WhiteboardState): WhiteboardNode[] {
  return subjectUris.map((subjectUri, index) => whiteboard.nodes.find(node => node.subjectUri === subjectUri) ?? {
    subjectUri,
    x: 32 + (index % 4) * 252,
    y: 32 + Math.floor(index / 4) * 156,
    width: DEFAULT_NODE_WIDTH,
    height: DEFAULT_NODE_HEIGHT,
    zIndex: index,
    groupId: null,
  });
}

function gridLines() {
  const lines: Array<{ key: string; p1: { x: number; y: number }; p2: { x: number; y: number } }> = [];
  for (let x = 0; x <= WORLD_WIDTH; x += 80) lines.push({ key: `x-${x}`, p1: { x, y: 0 }, p2: { x, y: WORLD_HEIGHT } });
  for (let y = 0; y <= WORLD_HEIGHT; y += 80) lines.push({ key: `y-${y}`, p1: { x: 0, y }, p2: { x: WORLD_WIDTH, y } });
  return lines;
}

function normalizeHex(value: string) {
  return /^#[0-9a-f]{6}$/i.test(value) ? value : '#697A8F';
}

function shortName(value: string) {
  const pieces = value.split(/[/#]/).filter(Boolean);
  return pieces.at(-1) ?? value;
}

function isAbsoluteHttpUri(value: string) {
  try {
    const url = new URL(value);
    return url.protocol === 'http:' || url.protocol === 'https:';
  } catch {
    return false;
  }
}

function clamp(value: number, minimum: number, maximum: number) {
  'worklet';
  return Math.min(maximum, Math.max(minimum, value));
}

const styles = StyleSheet.create({
  backdrop: { backgroundColor: 'rgba(0,0,0,.35)', flex: 1, justifyContent: 'flex-end' },
  canvas: { height: WORLD_HEIGHT, left: 0, position: 'absolute', top: 0, width: WORLD_WIDTH },
  card: { borderRadius: 12, borderWidth: StyleSheet.hairlineWidth, padding: 10, position: 'absolute' },
  cardTitle: { fontWeight: '800', marginBottom: 6 },
  container: { flex: 1 },
  disabled: { opacity: 0.3 },
  empty: { alignItems: 'center', bottom: 0, justifyContent: 'center', left: 0, position: 'absolute', right: 0, top: 0 },
  groupTitle: { fontSize: 11, fontWeight: '700', position: 'absolute' },
  hint: { fontSize: 11, paddingBottom: 6, paddingHorizontal: 10 },
  input: { borderRadius: 10, borderWidth: StyleSheet.hairlineWidth, marginTop: 14, minHeight: 48, paddingHorizontal: 12 },
  selection: { fontSize: 11, paddingHorizontal: 10, paddingVertical: 5 },
  selectedCard: { borderWidth: 3 },
  sheet: { borderTopLeftRadius: 20, borderTopRightRadius: 20, padding: 20 },
  sheetActions: { alignItems: 'center', flexDirection: 'row', flexWrap: 'wrap', gap: 8, justifyContent: 'flex-end', marginTop: 16 },
  sheetTitle: { fontSize: 18, fontWeight: '800', marginBottom: 6 },
  tool: { alignItems: 'center', minHeight: 40, justifyContent: 'center', paddingHorizontal: 9 },
  toolbar: { alignItems: 'center', paddingHorizontal: 4 },
  toolText: { color: LinxPalette.accent, fontWeight: '700' },
  validation: { color: LinxPalette.warning, marginTop: 8 },
  viewport: { flex: 1, overflow: 'hidden' },
  viewportDark: { backgroundColor: '#111820' },
  viewportLight: { backgroundColor: '#F4F7FA' },
  viewportSize: { bottom: 6, fontSize: 9, position: 'absolute', right: 8 },
  world: { height: WORLD_HEIGHT, left: 0, position: 'absolute', top: 0, width: WORLD_WIDTH },
  zoom: { minWidth: 48, textAlign: 'center' },
});
